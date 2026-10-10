import Foundation

struct MeasurementDataRangeColumn: Identifiable {
    var id: String   // range string or "default"
    var range: String
    var entries: [(metric: String, value: String, identityKey: String)]
}

struct MeasurementDataMethodCard: Identifiable {
    var id: String
    var method: String
    var columns: [MeasurementDataRangeColumn]
}

struct MeasurementDataDeviceGroup: Identifiable {
    var id: String
    var workflowID: String
    var device: String

    var displayHeader: String {
        device.isEmpty ? workflowID.uppercased() : "\(workflowID.uppercased()) · \(device)"
    }

    var cards: [MeasurementDataMethodCard]
}

// MARK: - 3ω Scaling Law run management (catalog-backed)

struct ScalingRunRow: Identifiable, Hashable {
    var id: String
    var runID: String
    var device: String
    var method: String
    var fitRange: String
    var alpha: Double
    var beta: Double
    var rSquared: Double
    var generatedAt: Date?
    var recordIDs: Set<String>
}

struct ScalingRunGroup: Identifiable, Hashable {
    var id: String
    var device: String
    var method: String
    var fitRange: String
    var runs: [ScalingRunRow]
}

struct ScalingLegacyRow: Identifiable, Hashable {
    var id: String
    var device: String
    var method: String
    var fitRange: String
    var missingMetrics: [String]
    var generatedAt: Date?
    var recordIDs: Set<String>
}

struct ThreeOmegaScalingLibrarySections {
    var groups: [ScalingRunGroup] = []
    var legacy: [ScalingLegacyRow] = []
}

enum LibraryMeasurementDataPresenter {
    private struct ResolvedRecord {
        var identityKey: String
        var workflowID: String
        var metric: String
        var value: Double
        var unit: String
        var method: String
        var range: String
        var device: String
    }

    static func buildDeviceGroups(from store: WorkbenchMeasurementDataStore?) -> [MeasurementDataDeviceGroup] {
        guard let store, !store.latestIndex.isEmpty else { return [] }
        let recordsByID = Dictionary(uniqueKeysWithValues: store.records.map { ($0.recordID, $0) })

        var resolved: [ResolvedRecord] = []
        for (key, pointer) in store.latestIndex {
            guard let record = recordsByID[pointer.recordID] else { continue }
            resolved.append(ResolvedRecord(
                identityKey: key,
                workflowID: record.workflowID,
                metric: record.metric,
                value: pointer.value,
                unit: pointer.canonicalUnit,
                method: record.conditions["v3method"] ?? "",
                range: record.conditions["range"] ?? "",
                device: record.conditions["device"] ?? ""
            ))
        }

        let byWfDevice = Dictionary(grouping: resolved, by: { "\($0.workflowID)|\($0.device)" })
        var groups: [MeasurementDataDeviceGroup] = []

        for wfDeviceKey in byWfDevice.keys.sorted() {
            let records = byWfDevice[wfDeviceKey]!
            let wfID = records.first?.workflowID ?? ""
            let device = records.first?.device ?? ""

            let byMethod = Dictionary(grouping: records, by: { $0.method })
            var cards: [MeasurementDataMethodCard] = []

            for method in byMethod.keys.sorted() {
                let methodRecords = byMethod[method]!

                var unitMap: [(metric: String, unit: String)] = []
                var seenMetrics = Set<String>()
                for r in methodRecords.sorted(by: { $0.metric < $1.metric }) {
                    if !r.unit.isEmpty && seenMetrics.insert(r.metric).inserted {
                        let displayMetric = r.metric == "r_squared" ? "r²" : r.metric
                        unitMap.append((metric: displayMetric, unit: r.unit))
                    }
                }

                let byRange = Dictionary(grouping: methodRecords, by: { $0.range })
                var columns: [MeasurementDataRangeColumn] = []

                for range in byRange.keys.sorted() {
                    let rangeRecords = byRange[range]!
                    let entries = rangeRecords
                        .sorted(by: { $0.metric < $1.metric })
                        .map { r in
                            let formatted = String(format: "%g", r.value)
                            return (metric: r.metric, value: formatted, identityKey: r.identityKey)
                        }
                    columns.append(MeasurementDataRangeColumn(
                        id: range.isEmpty ? "default" : range,
                        range: range,
                        entries: entries
                    ))
                }

                var cardMethod = method
                if !unitMap.isEmpty {
                    let unitStr = unitMap.map { "\($0.metric): \($0.unit)" }.joined(separator: ", ")
                    cardMethod = method.isEmpty ? "(\(unitStr))" : "\(method) (\(unitStr))"
                }

                cards.append(MeasurementDataMethodCard(
                    id: "\(wfID)|\(device)|\(method)",
                    method: cardMethod,
                    columns: columns
                ))
            }
            groups.append(MeasurementDataDeviceGroup(
                id: wfDeviceKey,
                workflowID: wfID,
                device: device,
                cards: cards
            ))
        }
        return groups
    }

    /// Builds the 3ω Scaling Law run-management sections from the shared
    /// catalog — grouped by device/angle → method → fit range, with every
    /// run individually visible (never collapsed to just `latestIndex`), plus
    /// a separate Legacy/Unlinked/Incomplete bucket for anything the catalog
    /// could not safely reconstruct into a complete run.
    static func buildScalingRunSections(from store: WorkbenchMeasurementDataStore?) -> ThreeOmegaScalingLibrarySections {
        guard let store else { return ThreeOmegaScalingLibrarySections() }
        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: store.records)
        var sections = ThreeOmegaScalingLibrarySections()
        guard !catalog.runs.isEmpty || !catalog.legacy.isEmpty else { return sections }

        let byGroupKey = Dictionary(grouping: catalog.runs, by: { "\($0.device)|\($0.method)|\($0.fitRange)" })
        let deviceOrder = ThreeOmegaScalingDeviceSortKey.sort(Array(Set(catalog.runs.map(\.device))))
        var deviceRank: [String: Int] = [:]
        for (index, device) in deviceOrder.enumerated() { deviceRank[device] = index }

        let sortedKeys = byGroupKey.keys.sorted { lhsKey, rhsKey in
            guard let lhs = byGroupKey[lhsKey]?.first, let rhs = byGroupKey[rhsKey]?.first else { return lhsKey < rhsKey }
            let lRank = deviceRank[lhs.device] ?? Int.max
            let rRank = deviceRank[rhs.device] ?? Int.max
            if lRank != rRank { return lRank < rRank }
            if lhs.method != rhs.method { return lhs.method < rhs.method }
            return lhs.fitRange < rhs.fitRange
        }

        for key in sortedKeys {
            guard let runsInGroup = byGroupKey[key] else { continue }
            let sortedRuns = runsInGroup.sorted { ($0.generatedAt ?? .distantPast) > ($1.generatedAt ?? .distantPast) }
            guard let first = sortedRuns.first else { continue }
            sections.groups.append(ScalingRunGroup(
                id: key,
                device: first.device,
                method: first.method,
                fitRange: first.fitRange,
                runs: sortedRuns.map { run in
                    ScalingRunRow(
                        id: run.id,
                        runID: run.runID,
                        device: run.device,
                        method: run.method,
                        fitRange: run.fitRange,
                        alpha: run.alpha,
                        beta: run.beta,
                        rSquared: run.rSquared,
                        generatedAt: run.generatedAt,
                        recordIDs: run.recordIDs
                    )
                }
            ))
        }

        sections.legacy = catalog.legacy
            .sorted { ($0.generatedAt ?? .distantPast) > ($1.generatedAt ?? .distantPast) }
            .map { legacy in
                ScalingLegacyRow(
                    id: legacy.id,
                    device: legacy.device,
                    method: legacy.method,
                    fitRange: legacy.fitRange,
                    missingMetrics: legacy.missingMetrics,
                    generatedAt: legacy.generatedAt,
                    recordIDs: legacy.recordIDs
                )
            }

        return sections
    }
}
