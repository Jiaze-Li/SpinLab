import Foundation
import SpinLabDomain

// MARK: - Page-independent 2ω / 3ω batch screening overview (#526)
//
// Summarises a scoped set of standard (V2) 3ω Datasets across Samples so a researcher (or a future Agent)
// can scan 3ω and 2ω crystal-orientation differences, repeat counts, and phase/comparability flags in one
// place before drilling down into raw sweeps and fits in the 3ω Workbench.
//
// Every scientific number comes from `ThreeOmegaStandardReader` + `ThreeOmegaFitUseCase` +
// `ThreeOmegaSampleComparison` — no second calculation pipeline, no auto-conclusions, no silent mixing of
// historical rounds.

enum ThreeOmegaBatchOverview {

    enum ScopeKind: String, CaseIterable, Equatable, Sendable, Identifiable {
        case activeRound
        case historical
        case merged

        var id: String { rawValue }
    }

    struct ScopeChoice: Equatable, Sendable, Identifiable {
        let kind: ScopeKind
        let title: String
        let datasetCount: Int

        var id: ScopeKind { kind }
    }

    enum DeltaStatus: String, Equatable, Sendable {
        case comparable
        case repeats
        case singleAngle
        case sameAngle
        case fitFailed
        case readFailed
        case unaligned
        case unrecorded
    }

    struct HarmonicDelta: Equatable, Sendable {
        /// (highAngle - lowAngle) in nV when each angle has a single measurement. Nil when not comparable, missing,
        /// failed, or when repeats are present (repeats are kept side-by-side and never averaged automatically).
        let deltaNV: Double?
        let repeatCount: Int
        let available: Bool
        var lowAngleValuesNV: [Double] = []
        var highAngleValuesNV: [Double] = []
        /// Actual crystal angles (degrees) present in this harmonic/method group, matching the computed delta/values.
        var anglesDeg: [Double] = []
        /// Explicit provenance status distinguishing unrecorded, read failure, fit failure, and non-comparable states.
        var status: DeltaStatus = .unrecorded
        /// Extraction method that actually produced `deltaNV` / values (nil when unavailable or failed).
        var actualMethod: ThreeOmegaV3Method? = nil
        /// True only when a fallback method substituted for the requested method (always false under strict overview).
        var usedFallback: Bool = false
        /// Crystal angles (degrees) where a sweep existed for this harmonic but the requested method's fit failed.
        var missingFitAnglesDeg: [Double] = []
        /// Source references (Dataset IDs) that contributed to this harmonic/method evaluation.
        var sourceRefs: Set<String> = []

        var hasRepeats: Bool { lowAngleValuesNV.count > 1 || highAngleValuesNV.count > 1 }
    }

    struct ConditionRow: Equatable, Sendable, Identifiable {
        let id: String
        let conditionLabel: String
        let angleSummary: String
        let threeOmegaWA: HarmonicDelta
        let threeOmegaHFE: HarmonicDelta
        let twoOmegaWA: HarmonicDelta
        let twoOmegaHFE: HarmonicDelta
        let flags: [String]
    }

    struct SampleRow: Equatable, Sendable, Identifiable {
        var id: String { sampleKey }
        let sampleKey: String
        let sampleName: String
        let deviceLabels: [String]
        let sourceIDs: Set<String>
        let conditions: [ConditionRow]
        let hasRepeats: Bool
        let statusNote: String?
    }

    struct Snapshot: Equatable, Sendable {
        let activeScope: ScopeKind
        let scopeChoices: [ScopeChoice]
        let rows: [SampleRow]
    }

    /// Partitions 3ω catalog entries into active-round vs historical sources without mutating anything.
    /// When `recentImportSourceIDs` is non-empty, those exact Sources define the active round; otherwise,
    /// if entries span 2+ calendar days by `measuredAtDate`, the latest calendar day defines the active round.
    static func partitionSources(
        entries: [MeasurementCatalogEntry],
        recentImportSourceIDs: Set<String>
    ) -> (active: Set<String>, historical: Set<String>, label: String?) {
        let allSources = Set(entries.map(\.sourceID))
        let matchedRecent = allSources.intersection(recentImportSourceIDs)
        if !matchedRecent.isEmpty {
            return (matchedRecent, allSources.subtracting(matchedRecent), "This Import")
        }
        let calendar = Calendar(identifier: .gregorian)
        var dayBySource: [String: Date] = [:]
        for entry in entries {
            guard let date = entry.measuredAtDate else { continue }
            let day = calendar.startOfDay(for: date)
            if let existing = dayBySource[entry.sourceID] {
                if day > existing { dayBySource[entry.sourceID] = day }
            } else {
                dayBySource[entry.sourceID] = day
            }
        }
        let distinctDays = Set(dayBySource.values)
        guard distinctDays.count >= 2, let latestDay = distinctDays.max() else {
            return (allSources, [], nil)
        }
        let latestSources = Set(dayBySource.filter { $0.value == latestDay }.keys)
        return (latestSources, allSources.subtracting(latestSources), "Latest Round")
    }

    /// Computes the batch overview for the chosen scope using the single canonical 3ω reader/fitter/comparison.
    static func build(
        entries: [MeasurementCatalogEntry],
        recentImportSourceIDs: Set<String>,
        requestedScope: ScopeKind?,
        resolve: (MeasurementCatalogEntry) throws -> ResolvedMeasurement
    ) -> Snapshot {
        let threeOmegaEntries = entries.filter {
            $0.workflowOrigin.isConfirmed && $0.workflowID?.lowercased() == WorkflowKey.threeOmega.rawValue.lowercased()
        }
        guard !threeOmegaEntries.isEmpty else {
            return Snapshot(activeScope: .merged, scopeChoices: [], rows: [])
        }

        let partition = partitionSources(entries: threeOmegaEntries, recentImportSourceIDs: recentImportSourceIDs)
        let hasSplit = !partition.active.isEmpty && !partition.historical.isEmpty
        let roundLabel = partition.label ?? "Latest Round"

        let activeEntries = threeOmegaEntries.filter { partition.active.contains($0.sourceID) }
        let historicalEntries = threeOmegaEntries.filter { partition.historical.contains($0.sourceID) }

        var choices: [ScopeChoice] = []
        if hasSplit {
            choices.append(ScopeChoice(kind: .activeRound, title: roundLabel, datasetCount: activeEntries.count))
            choices.append(ScopeChoice(kind: .historical, title: "Historical", datasetCount: historicalEntries.count))
            choices.append(ScopeChoice(kind: .merged, title: "All (Merged)", datasetCount: threeOmegaEntries.count))
        } else {
            choices.append(ScopeChoice(kind: .merged, title: "All", datasetCount: threeOmegaEntries.count))
        }

        let effectiveScope: ScopeKind = {
            if let requestedScope, choices.contains(where: { $0.kind == requestedScope }) {
                return requestedScope
            }
            if hasSplit && !recentImportSourceIDs.isEmpty { return .activeRound }
            return .merged
        }()

        let scopedEntries: [MeasurementCatalogEntry] = {
            switch effectiveScope {
            case .activeRound: return activeEntries
            case .historical: return historicalEntries
            case .merged: return threeOmegaEntries
            }
        }()

        let bySample = Dictionary(grouping: scopedEntries) { entry in
            entry.sampleKey.isEmpty ? entry.sampleDisplayName : entry.sampleKey
        }
        let reader = ThreeOmegaStandardReader()
        let fitter = ThreeOmegaFitUseCase()

        let rows: [SampleRow] = bySample.keys.map { sampleKey -> SampleRow in
            let sampleEntries = bySample[sampleKey] ?? []
            let sampleName = sampleEntries.first?.sampleDisplayName ?? sampleKey
            var allRecords: [SweepRecord] = []
            var sweeps3: [ThreeOmegaFieldSweepResult] = []
            var sweeps2: [ThreeOmegaFieldSweepResult] = []
            var hasQuadY = false
            var devices = Set<String>()
            var unrecorded2Count = 0
            var unrecorded3Count = 0
            var attributedReadFailures2: [AttributedReadFailure] = []
            var attributedReadFailures3: [AttributedReadFailure] = []
            var unattributedReadFailure2Count = 0
            var unattributedReadFailure3Count = 0
            var resolveFailureCount = 0

            for entry in sampleEntries {
                let confirmed = entry.conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value)
                if let dev = TypedConditionAccessor.deviceName(conditions: confirmed) {
                    devices.insert(SampleDeviceKey(conditionText: dev)?.canonical ?? dev)
                }
                let resolved: ResolvedMeasurement
                do {
                    resolved = try resolve(entry)
                } catch {
                    resolveFailureCount += 1
                    continue
                }
                for harmonic in [3, 2] {
                    do {
                        let reading = try reader.read(resolved, harmonic: harmonic)
                        var fitted = fitter.process(signals: reading.signals)
                        fitted.standardInput = reading.input
                        fitted.sourceFilePath = entry.datasetID
                        allRecords.append(SweepRecord(harmonic: harmonic, sweep: fitted))
                        if harmonic == 3 { sweeps3.append(fitted) } else { sweeps2.append(fitted) }
                        if reading.warnings.contains(where: { $0.contains("quadrature Y") }) { hasQuadY = true }
                    } catch ThreeOmegaStandardReadError.harmonicNotAvailable {
                        if harmonic == 3 { unrecorded3Count += 1 } else { unrecorded2Count += 1 }
                    } catch {
                        if let failure = extractReadFailure(from: resolved, sourceRef: entry.datasetID) {
                            if harmonic == 3 { attributedReadFailures3.append(failure) } else { attributedReadFailures2.append(failure) }
                        } else {
                            if harmonic == 3 { unattributedReadFailure3Count += 1 } else { unattributedReadFailure2Count += 1 }
                        }
                    }
                }
            }

            let refSettings = ThreeOmegaSampleComparison.Settings()
            let keyFn: (SweepRecord) -> ThreeOmegaSampleComparison.ConditionKeyInput = { rec in
                ThreeOmegaSampleComparison.ConditionKeyInput(
                    temperatureK: rec.sweep.temperatureK,
                    currentA: abs(rec.sweep.iRms),
                    frequencyHz: rec.sweep.frequencyHz,
                    tieBreaker: "\(rec.harmonic)|\(rec.sweep.stableSourceRef)"
                )
            }
            let multiplicity = ThreeOmegaSampleComparison.conditionMultiplicity(allRecords, settings: refSettings, key: keyFn)
            let hasMultipleCurrents = multiplicity.hasMultipleCurrents
                || (!allRecords.isEmpty && (attributedReadFailures2 + attributedReadFailures3).contains { $0.currentA == nil })

            // Cluster each (harmonic, method) independently via ThreeOmegaSampleComparison.compute so
            // BatchOverview, Workbench SampleComparison, formal plot, and reopen share identical group
            // membership, provenance, and deltas (an extra 2ω sweep or missing HFE fit never shifts another
            // harmonic/method's anchor under the 0.5 K tolerance).
            let res3WA = ThreeOmegaSampleComparison.compute(sweeps: sweeps3, quantity: .rahe3omega, method: .window, settings: refSettings, allowMethodFallback: false)
            let res3HFE = ThreeOmegaSampleComparison.compute(sweeps: sweeps3, quantity: .rahe3omega, method: .highField, settings: refSettings, allowMethodFallback: false)
            let res2WA = ThreeOmegaSampleComparison.compute(sweeps: sweeps2, quantity: .rahe3omega, method: .window, settings: refSettings, allowMethodFallback: false)
            let res2HFE = ThreeOmegaSampleComparison.compute(sweeps: sweeps2, quantity: .rahe3omega, method: .highField, settings: refSettings, allowMethodFallback: false)

            var buckets: [String: ConditionBucket] = [:]
            func bucket(for group: ThreeOmegaSampleComparison.Group) -> String {
                let sig = groupSignature(sampleKey: sampleKey, group: group)
                if buckets[sig] == nil {
                    buckets[sig] = ConditionBucket(id: sig, temperatureK: group.temperatureK, temperatureRangeK: group.temperatureRangeK, currentA: group.currentA, frequencyHz: group.frequencyHz)
                }
                return sig
            }

            for group in res3WA.comparableGroups + res3WA.notComparableGroups {
                let sig = bucket(for: group)
                buckets[sig]?.group3WA = group
            }
            for group in res2WA.comparableGroups + res2WA.notComparableGroups {
                let sig = bucket(for: group)
                buckets[sig]?.group2WA = group
            }

            // Attach HFE groups strictly to matching WA signatures, or to a WA bucket only when the HFE
            // group is a surviving subset of that WA row whose omitted members are all missing-fit items
            // (so Scenario 5 surfaces fitFailed cleanly). Any HFE group formed independently of WA stays
            // its own row with exact SampleComparison membership and delta.
            let missing3Refs = Set(res3HFE.missingFitItems.map(\.sourceRef))
            let missing2Refs = Set(res2HFE.missingFitItems.map(\.sourceRef))

            func attachHFE(_ res: ThreeOmegaSampleComparison.Result, missingRefs: Set<String>, isThree: Bool) {
                for group in res.comparableGroups + res.notComparableGroups {
                    let sig = groupSignature(sampleKey: sampleKey, group: group)
                    let target: String
                    if buckets[sig] != nil {
                        target = sig
                    } else if let parentSig = buckets.values.first(where: { b in
                        guard let wa = isThree ? b.group3WA : b.group2WA else { return false }
                        let waRefs = Set(wa.points.map(\.sourceRef))
                        return Set(group.points.map(\.sourceRef)).isSubset(of: waRefs)
                            && waRefs.subtracting(group.points.map(\.sourceRef)).isSubset(of: missingRefs)
                            && !missingRefs.isDisjoint(with: waRefs)
                    })?.id {
                        target = parentSig
                    } else {
                        target = bucket(for: group)
                    }
                    if isThree { buckets[target]?.group3HFE = group } else { buckets[target]?.group2HFE = group }
                }
            }
            attachHFE(res3HFE, missingRefs: missing3Refs, isThree: true)
            attachHFE(res2HFE, missingRefs: missing2Refs, isThree: false)

            let sortedBuckets = buckets.values.sorted { lhs, rhs in
                let lf = lhs.frequencyHz ?? -1
                let rf = rhs.frequencyHz ?? -1
                return (lhs.temperatureK, lhs.currentA, lf, lhs.id) < (rhs.temperatureK, rhs.currentA, rf, rhs.id)
            }

            var conditions: [ConditionRow] = []
            var anyRepeats = false
            var anyUnaligned = false
            var anyUnalignedMethod = false
            let attribution3 = attributeFailures(attributedReadFailures3, harmonic: 3, to: sortedBuckets, settings: refSettings)
            let attribution2 = attributeFailures(attributedReadFailures2, harmonic: 2, to: sortedBuckets, settings: refSettings)

            for b in sortedBuckets {
                let condLabel = formatConditionLabel(
                    temperatureK: b.temperatureK, temperatureRangeK: b.temperatureRangeK, currentA: b.currentA, frequencyHz: b.frequencyHz,
                    hasMultipleCurrents: hasMultipleCurrents, hasMultipleFrequencies: multiplicity.hasMultipleFrequencies
                )

                let rowFailures3 = attribution3.uniqueByBucket[b.id] ?? []
                let rowFailures2 = attribution2.uniqueByBucket[b.id] ?? []
                let unaligned3 = b.group3WA == nil && b.group3HFE == nil && hasUnalignedSlot(b, harmonic: 3, method: nil, in: sortedBuckets, settings: refSettings)
                let unaligned2 = b.group2WA == nil && b.group2HFE == nil && hasUnalignedSlot(b, harmonic: 2, method: nil, in: sortedBuckets, settings: refSettings)
                let unaligned3WA = b.group3WA == nil && hasUnalignedSlot(b, harmonic: 3, method: .window, in: sortedBuckets, settings: refSettings)
                let unaligned3HFE = b.group3HFE == nil && hasUnalignedSlot(b, harmonic: 3, method: .highField, in: sortedBuckets, settings: refSettings)
                let unaligned2WA = b.group2WA == nil && hasUnalignedSlot(b, harmonic: 2, method: .window, in: sortedBuckets, settings: refSettings)
                let unaligned2HFE = b.group2HFE == nil && hasUnalignedSlot(b, harmonic: 2, method: .highField, in: sortedBuckets, settings: refSettings)
                if unaligned3 || unaligned2 { anyUnaligned = true }
                if unaligned3WA || unaligned3HFE || unaligned2WA || unaligned2HFE { anyUnalignedMethod = true }

                let d3WA = deltaFromGroup(b.group3WA, method: .window, emptyStatus: !rowFailures3.isEmpty ? .readFailed : (unaligned3WA ? .unaligned : .unrecorded))
                let d3HFE = deltaFromHFE(hfeGroup: b.group3HFE, waGroup: b.group3WA, missingFitItems: res3HFE.missingFitItems, emptyStatus: !rowFailures3.isEmpty ? .readFailed : (unaligned3HFE ? .unaligned : .unrecorded))
                let d2WA = deltaFromGroup(b.group2WA, method: .window, emptyStatus: !rowFailures2.isEmpty ? .readFailed : (unaligned2WA ? .unaligned : .unrecorded))
                let d2HFE = deltaFromHFE(hfeGroup: b.group2HFE, waGroup: b.group2WA, missingFitItems: res2HFE.missingFitItems, emptyStatus: !rowFailures2.isEmpty ? .readFailed : (unaligned2HFE ? .unaligned : .unrecorded))

                let maxRepeats = max(d3WA.repeatCount, d3HFE.repeatCount, d2WA.repeatCount, d2HFE.repeatCount)
                if maxRepeats > 0 { anyRepeats = true }

                let angles3 = distinctAngles(in: (b.group3WA?.points ?? []) + (b.group3HFE?.points ?? []))
                let angles2 = distinctAngles(in: (b.group2WA?.points ?? []) + (b.group2HFE?.points ?? []))
                let devices3 = distinctDevicesWithAngle(in: (b.group3WA?.points ?? []) + (b.group3HFE?.points ?? []))
                let devices2 = distinctDevicesWithAngle(in: (b.group2WA?.points ?? []) + (b.group2HFE?.points ?? []))
                let angleSummary = formatPerHarmonicAngleSummary(angles2: angles2, angles3: angles3)

                var flags: [String] = []
                let comparable2 = angles2.count >= 2
                let comparable3 = angles3.count >= 2
                if !comparable2 && !comparable3 {
                    let isSameAngle = (devices2.count >= 2 && angles2.count == 1) || (devices3.count >= 2 && angles3.count == 1)
                    flags.append(isSameAngle ? "same angle" : "single direction")
                }
                if maxRepeats > 0 { flags.append("repeats") }
                if !rowFailures2.isEmpty { flags.append("2ω read failed") }
                if unaligned2 { flags.append("2ω unaligned") }
                else if rowFailures2.isEmpty && b.group2WA == nil && b.group2HFE == nil { flags.append("no 2ω") }
                if !rowFailures3.isEmpty { flags.append("3ω read failed") }
                if unaligned3 { flags.append("3ω unaligned") }
                else if rowFailures3.isEmpty && b.group3WA == nil && b.group3HFE == nil { flags.append("no 3ω") }
                if d3HFE.status == .fitFailed || !d3HFE.missingFitAnglesDeg.isEmpty {
                    flags.append(formatFitFailedFlag(prefix: "3ω HFE fit failed", angles: d3HFE.missingFitAnglesDeg))
                }
                if d2HFE.status == .fitFailed || !d2HFE.missingFitAnglesDeg.isEmpty {
                    flags.append(formatFitFailedFlag(prefix: "2ω HFE fit failed", angles: d2HFE.missingFitAnglesDeg))
                }

            conditions.append(ConditionRow(
                id: b.id, conditionLabel: condLabel, angleSummary: angleSummary,
                threeOmegaWA: d3WA, threeOmegaHFE: d3HFE, twoOmegaWA: d2WA, twoOmegaHFE: d2HFE, flags: flags
            ))
            }

            var statusParts: [String] = []
            if resolveFailureCount > 0 {
                statusParts.append("\(resolveFailureCount) read failed (unattributed)")
            }
            appendHarmonicStatus(
                label: "2ω", hasAny: !sweeps2.isEmpty, unrecordedCount: unrecorded2Count,
                attribution: attribution2, unattributedReadFailureCount: unattributedReadFailure2Count,
                into: &statusParts
            )
            appendHarmonicStatus(
                label: "3ω", hasAny: !sweeps3.isEmpty, unrecordedCount: unrecorded3Count,
                attribution: attribution3, unattributedReadFailureCount: unattributedReadFailure3Count,
                into: &statusParts
            )
            if anyUnaligned { statusParts.append("2ω/3ω unaligned (separate rows)") }
            else if anyUnalignedMethod { statusParts.append("WA/HFE unaligned (separate rows)") }
            if hasQuadY { statusParts.append("check 2ω/3ω Y phase") }

            return SampleRow(
                sampleKey: sampleKey, sampleName: sampleName, deviceLabels: devices.sorted(),
                sourceIDs: Set(sampleEntries.map(\.sourceID)), conditions: conditions, hasRepeats: anyRepeats,
                statusNote: statusParts.isEmpty ? nil : statusParts.joined(separator: " · ")
            )
        }.sorted { ($0.sampleName, $0.sampleKey) < ($1.sampleName, $1.sampleKey) }

        return Snapshot(
            activeScope: effectiveScope,
            scopeChoices: choices,
            rows: rows
        )
    }

    static func formatAngleSummary(_ angles: [Double]) -> String {
        if let lo = angles.first, let hi = angles.last, angles.count >= 2 {
            return String(format: "%g° − %g°", hi, lo)
        } else if let only = angles.first {
            return String(format: "%g° only", only)
        } else {
            return "no angle"
        }
    }

    private struct SweepRecord {
        let harmonic: Int
        let sweep: ThreeOmegaFieldSweepResult
    }

    private struct AttributedReadFailure {
        let temperatureK: Double
        let currentA: Double?
        let frequencyHz: Double?
        let sourceRef: String
    }

    private struct FailureAttribution {
        var uniqueByBucket: [String: [AttributedReadFailure]] = [:]
        var ambiguous: [AttributedReadFailure] = []
        var unmatched: [AttributedReadFailure] = []
    }

    private struct ConditionBucket {
        let id: String
        let temperatureK: Double
        let temperatureRangeK: ClosedRange<Double>
        let currentA: Double
        let frequencyHz: Double?
        var group3WA: ThreeOmegaSampleComparison.Group? = nil
        var group3HFE: ThreeOmegaSampleComparison.Group? = nil
        var group2WA: ThreeOmegaSampleComparison.Group? = nil
        var group2HFE: ThreeOmegaSampleComparison.Group? = nil
    }

    private static func extractReadFailure(from resolved: ResolvedMeasurement, sourceRef: String) -> AttributedReadFailure? {
        guard case let .standardized(std) = resolved.table else { return nil }
        let tempK: Double? = {
            for origin in [SignalValueOrigin.setpoint, nil] {
                if let col = std.columns.first(where: {
                    $0.semantics?.quantity == .temperature
                        && (origin == nil || $0.semantics?.valueOrigin == origin)
                        && $0.valueUnit == .temperature(.kelvin)
                }) {
                    let finite = col.values.filter(\.isFinite)
                    if !finite.isEmpty { return mean(finite) }
                }
            }
            if let fallback = TypedConditionAccessor.temperatureK(conditions: resolved.conditions), fallback.isFinite {
                return fallback
            }
            return nil
        }()
        guard let temperatureK = tempK else { return nil }

        let currentA: Double? = {
            guard let col = std.columns.first(where: {
                $0.semantics?.quantity == .current
                    && $0.semantics?.role == .excitation
                    && $0.valueUnit == .current(.milliampere)
            }) else { return nil }
            let finite = col.values.filter { $0.isFinite && $0 > 0 }
            guard !finite.isEmpty else { return nil }
            let mA = mean(finite)
            return col.semantics?.amplitudeBasis == .peak ? mA * 1e-3 / 2.0.squareRoot() : mA * 1e-3
        }()

        let frequencyHz: Double? = {
            guard let col = std.columns.first(where: { $0.semantics?.quantity == .frequency }) else { return nil }
            let finite = col.values.filter { $0.isFinite && $0 > 0 }
            guard !finite.isEmpty else { return nil }
            let avg = mean(finite)
            switch col.valueUnit {
            case .frequency(.hertz): return avg
            case .frequency(.kilohertz): return avg * 1000
            default: return nil
            }
        }()

        return AttributedReadFailure(
            temperatureK: temperatureK,
            currentA: currentA,
            frequencyHz: frequencyHz,
            sourceRef: sourceRef
        )
    }

    private static func conditionsMatch(
        tempRange: ClosedRange<Double>, currentA: Double, frequencyHz: Double?,
        bucket: ConditionBucket, settings: ThreeOmegaSampleComparison.Settings
    ) -> Bool {
        guard tempRange.upperBound >= bucket.temperatureRangeK.lowerBound - settings.temperatureToleranceK,
              tempRange.lowerBound <= bucket.temperatureRangeK.upperBound + settings.temperatureToleranceK,
              abs(currentA - bucket.currentA) <= settings.currentRelativeTolerance * max(abs(currentA), abs(bucket.currentA)) else { return false }
        switch (frequencyHz, bucket.frequencyHz) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a - b) <= settings.frequencyRelativeTolerance * max(abs(a), abs(b))
        default: return false
        }
    }

    private static func failureMatchesBucket(_ failure: AttributedReadFailure, bucket: ConditionBucket, settings: ThreeOmegaSampleComparison.Settings) -> Bool {
        guard let failureI = failure.currentA else { return false }
        return conditionsMatch(tempRange: failure.temperatureK...failure.temperatureK, currentA: failureI, frequencyHz: failure.frequencyHz, bucket: bucket, settings: settings)
    }

    private static func slotRefs(_ b: ConditionBucket, harmonic: Int, method: ThreeOmegaV3Method?) -> Set<String> {
        let groups: [ThreeOmegaSampleComparison.Group?] = switch (harmonic, method) {
        case (3, .window): [b.group3WA]
        case (3, .highField): [b.group3HFE]
        case (3, nil): [b.group3WA, b.group3HFE]
        case (2, .window): [b.group2WA]
        case (2, .highField): [b.group2HFE]
        case (2, nil): [b.group2WA, b.group2HFE]
        default: []
        }
        return Set(groups.compactMap { $0 }.flatMap { $0.points.map(\.sourceRef) })
    }

    private static func hasUnalignedSlot(_ bucket: ConditionBucket, harmonic: Int, method: ThreeOmegaV3Method?, in buckets: [ConditionBucket], settings: ThreeOmegaSampleComparison.Settings) -> Bool {
        let ownRefs = bucketSourceRefs(bucket)
        guard !ownRefs.isEmpty else { return false }
        return buckets.contains { other in
            guard other.id != bucket.id else { return false }
            let otherRefs = slotRefs(other, harmonic: harmonic, method: method)
            return !otherRefs.isEmpty
                && conditionsMatch(tempRange: other.temperatureRangeK, currentA: other.currentA, frequencyHz: other.frequencyHz, bucket: bucket, settings: settings)
                && !ownRefs.isDisjoint(with: otherRefs)
        }
    }

    private static func bucketSourceRefs(_ b: ConditionBucket) -> Set<String> {
        Set([b.group3WA, b.group3HFE, b.group2WA, b.group2HFE].compactMap { $0 }.flatMap { $0.points.map(\.sourceRef) })
    }

    private static func attributeFailures(
        _ failures: [AttributedReadFailure],
        harmonic: Int,
        to buckets: [ConditionBucket],
        settings: ThreeOmegaSampleComparison.Settings
    ) -> FailureAttribution {
        let sameHarmonicBuckets = buckets.filter {
            harmonic == 2 ? ($0.group2WA != nil || $0.group2HFE != nil) : ($0.group3WA != nil || $0.group3HFE != nil)
        }
        var result = FailureAttribution()
        for failure in failures {
            let preferred = sameHarmonicBuckets.filter { failureMatchesBucket(failure, bucket: $0, settings: settings) }
            let matching = preferred.isEmpty ? buckets.filter { failureMatchesBucket(failure, bucket: $0, settings: settings) } : preferred
            if matching.count == 1 {
                result.uniqueByBucket[matching[0].id, default: []].append(failure)
            } else if matching.count > 1 {
                result.ambiguous.append(failure)
            } else {
                result.unmatched.append(failure)
            }
        }
        return result
    }

    private static func appendHarmonicStatus(
        label: String,
        hasAny: Bool,
        unrecordedCount: Int,
        attribution: FailureAttribution,
        unattributedReadFailureCount: Int,
        into parts: inout [String]
    ) {
        let unique = attribution.uniqueByBucket.values.flatMap { $0 }
        let hasReadFailure = !unique.isEmpty || !attribution.ambiguous.isEmpty || !attribution.unmatched.isEmpty || unattributedReadFailureCount > 0
        if !attribution.ambiguous.isEmpty {
            parts.append("\(label) read failed (ambiguous: \(attribution.ambiguous.map(formatReadFailure).sorted().joined(separator: ", ")))")
        }
        if !attribution.unmatched.isEmpty {
            parts.append("\(label) read failed (\(attribution.unmatched.map(formatReadFailure).sorted().joined(separator: ", ")))")
        }
        if !unique.isEmpty {
            parts.append("\(label) read failed (\(unique.map(formatReadFailure).sorted().joined(separator: ", ")))")
        }
        if unattributedReadFailureCount > 0 {
            parts.append("\(label) read failed (unattributed: \(unattributedReadFailureCount))")
        }
        if unrecordedCount > 0 && !hasAny {
            parts.append(hasReadFailure ? "\(label) not recorded (\(unrecordedCount))" : "\(label) not recorded")
        }
    }

    private static func formatReadFailure(_ failure: AttributedReadFailure) -> String {
        let temp = String(format: "%g K", (failure.temperatureK * 10).rounded() / 10)
        let current = failure.currentA.map(ThreeOmegaSampleComparison.currentText) ?? "current unknown"
        return "\(temp), \(current), \(ThreeOmegaSampleComparison.frequencyText(failure.frequencyHz)) [\(failure.sourceRef)]"
    }

    private static func formatFitFailedFlag(prefix: String, angles: [Double]) -> String {
        guard !angles.isEmpty else { return prefix }
        let list = angles.map { String(format: "%g°", $0) }.joined(separator: ", ")
        return "\(prefix) (\(list))"
    }

    private static func formatPerHarmonicAngleSummary(angles2: [Double], angles3: [Double]) -> String {
        let s2 = angles2.isEmpty ? nil : formatAngleSummary(angles2)
        let s3 = angles3.isEmpty ? nil : formatAngleSummary(angles3)
        switch (s2, s3) {
        case let (a?, b?) where a == b: return a
        case let (a?, b?): return "2ω: \(a) · 3ω: \(b)"
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return "no angle"
        }
    }

    private static func groupSignature(sampleKey: String, group: ThreeOmegaSampleComparison.Group) -> String {
        let members = group.points.map { p in
            let tBits = String(p.temperatureK.bitPattern, radix: 16)
            let iBits = String(p.currentA.bitPattern, radix: 16)
            let fBits = p.frequencyHz.map { String($0.bitPattern, radix: 16) } ?? "nil"
            return "\(p.sourceRef):\(tBits):\(iBits):\(fBits)"
        }.sorted().joined(separator: ";")
        return "\(sampleKey)|\(members)"
    }

    private static func formatConditionLabel(
        temperatureK: Double,
        temperatureRangeK: ClosedRange<Double>,
        currentA: Double,
        frequencyHz: Double?,
        hasMultipleCurrents: Bool,
        hasMultipleFrequencies: Bool
    ) -> String {
        var t = String(format: "%g K", (temperatureK * 10).rounded() / 10)
        if temperatureRangeK.upperBound - temperatureRangeK.lowerBound > 0.05 {
            t += String(format: " (%g–%g K)", (temperatureRangeK.lowerBound * 100).rounded() / 100, (temperatureRangeK.upperBound * 100).rounded() / 100)
        }
        var parts = [t]
        if hasMultipleCurrents { parts.append(ThreeOmegaSampleComparison.currentText(currentA)) }
        if hasMultipleFrequencies { parts.append(ThreeOmegaSampleComparison.frequencyText(frequencyHz)) }
        return parts.joined(separator: ", ")
    }

    private static func distinctAngles(in points: [ThreeOmegaSampleComparison.Point]) -> [Double] {
        var seen = Set<Int>()
        var result: [Double] = []
        for angle in points.compactMap(\.angle).sorted() {
            let bucket = Int((angle * 10).rounded())
            if seen.insert(bucket).inserted {
                result.append(Double(bucket) / 10.0)
            }
        }
        return result
    }

    private static func distinctDevicesWithAngle(in points: [ThreeOmegaSampleComparison.Point]) -> [String] {
        var seen = Set<String>()
        return points.compactMap { point -> (Double, String)? in
            guard let angle = point.angle else { return nil }
            return (angle, point.device)
        }
        .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        .compactMap { seen.insert($0.1).inserted ? $0.1 : nil }
    }

    private static func deltaFromHFE(
        hfeGroup: ThreeOmegaSampleComparison.Group?,
        waGroup: ThreeOmegaSampleComparison.Group?,
        missingFitItems: [ThreeOmegaSampleComparison.MissingFitItem],
        emptyStatus: DeltaStatus
    ) -> HarmonicDelta {
        let rowMissing: [ThreeOmegaSampleComparison.MissingFitItem] = {
            guard let waGroup else { return [] }
            let waRefs = Set(waGroup.points.map(\.sourceRef))
            return missingFitItems.filter { waRefs.contains($0.sourceRef) }
        }()
        let missingAngles = Array(Set(rowMissing.compactMap { item in
            item.angle.map { ($0 * 10).rounded() / 10.0 }
        })).sorted()

        if let hfeGroup {
            var delta = deltaFromGroup(hfeGroup, method: .highField, emptyStatus: emptyStatus)
            delta.missingFitAnglesDeg = missingAngles
            return delta
        }

        if let waGroup, !rowMissing.isEmpty {
            let waRefs = Set(waGroup.points.map(\.sourceRef))
            return HarmonicDelta(
                deltaNV: nil,
                repeatCount: 0,
                available: false,
                anglesDeg: distinctAngles(in: waGroup.points),
                status: .fitFailed,
                actualMethod: nil,
                usedFallback: false,
                missingFitAnglesDeg: missingAngles,
                sourceRefs: waRefs
            )
        }
        return deltaFromGroup(nil, method: .highField, emptyStatus: emptyStatus)
    }

    private static func deltaFromGroup(
        _ group: ThreeOmegaSampleComparison.Group?,
        method: ThreeOmegaV3Method,
        emptyStatus: DeltaStatus
    ) -> HarmonicDelta {
        guard let group else {
            return HarmonicDelta(deltaNV: nil, repeatCount: 0, available: false, status: emptyStatus)
        }
        let points = group.points
        let allSourceRefs = Set(points.map(\.sourceRef))

        var angleBuckets: [Int: [(device: String, valueNV: Double, sourceRef: String)]] = [:]
        for p in points {
            guard let angle = p.angle else { continue }
            let bucket = Int((angle * 10).rounded())
            angleBuckets[bucket, default: []].append((p.device, p.value * p.currentA * 1e9, p.sourceRef))
        }
        let angles = angleBuckets.keys.sorted().map { Double($0) / 10.0 }
        let deviceCounts = Dictionary(grouping: points, by: \.device).mapValues(\.count)
        let repeatCount = deviceCounts.values.filter { $0 >= 2 }.map { $0 - 1 }.reduce(0, +)

        guard angles.count >= 2, let loBucket = angleBuckets.keys.sorted().first, let hiBucket = angleBuckets.keys.sorted().last else {
            let devicesWithAngle = Set(points.filter { $0.angle != nil }.map(\.device))
            let status: DeltaStatus = points.isEmpty ? .fitFailed : (devicesWithAngle.count >= 2 ? .sameAngle : .singleAngle)
            return HarmonicDelta(
                deltaNV: nil,
                repeatCount: repeatCount,
                available: !points.isEmpty,
                anglesDeg: angles,
                status: status,
                actualMethod: points.isEmpty ? nil : method,
                usedFallback: false,
                sourceRefs: allSourceRefs
            )
        }

        let loItems = (angleBuckets[loBucket] ?? []).sorted { ($0.sourceRef, $0.device) < ($1.sourceRef, $1.device) }
        let hiItems = (angleBuckets[hiBucket] ?? []).sorted { ($0.sourceRef, $0.device) < ($1.sourceRef, $1.device) }
        let loVals = loItems.map(\.valueNV)
        let hiVals = hiItems.map(\.valueNV)
        guard !loVals.isEmpty, !hiVals.isEmpty else {
            return HarmonicDelta(deltaNV: nil, repeatCount: repeatCount, available: false, anglesDeg: angles, status: .fitFailed, sourceRefs: allSourceRefs)
        }
        // Keep repeated measurements side-by-side; never average them automatically.
        if loVals.count > 1 || hiVals.count > 1 {
            return HarmonicDelta(
                deltaNV: nil, repeatCount: max(repeatCount, max(loVals.count, hiVals.count) - 1), available: true,
                lowAngleValuesNV: loVals, highAngleValuesNV: hiVals, anglesDeg: angles,
                status: .repeats, actualMethod: method, usedFallback: false, sourceRefs: Set((loItems + hiItems).map(\.sourceRef))
            )
        }
        return HarmonicDelta(
            deltaNV: hiVals[0] - loVals[0], repeatCount: repeatCount, available: true,
            lowAngleValuesNV: loVals, highAngleValuesNV: hiVals, anglesDeg: angles,
            status: .comparable, actualMethod: method, usedFallback: false, sourceRefs: Set((loItems + hiItems).map(\.sourceRef))
        )
    }

    private static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }
}

/// Read-only loader for `ThreeOmegaBatchOverview` from the open standard (V2) Library.
struct ThreeOmegaBatchOverviewLoader {
    let service: LibraryAssetService

    init(service: LibraryAssetService = LibraryAssetService(libraryStore: LibraryStore())) {
        self.service = service
    }

    static func load(
        settings: LibrarySettings,
        recentImportSourceIDs: Set<String>,
        requestedScope: ThreeOmegaBatchOverview.ScopeKind?
    ) async -> ThreeOmegaBatchOverview.Snapshot {
        guard let rootPath = settings.rootPath, !rootPath.isEmpty else {
            return ThreeOmegaBatchOverview.Snapshot(activeScope: .merged, scopeChoices: [], rows: [])
        }
        return await Task.detached(priority: .utility) {
            (try? LibraryRootAccess().withAccess(settings: settings) { rootURL in
                guard case .v2 = LibraryLayoutRouter.resolve(rootURL: rootURL) else {
                    return ThreeOmegaBatchOverview.Snapshot(activeScope: .merged, scopeChoices: [], rows: [])
                }
                let loader = ThreeOmegaBatchOverviewLoader()
                let catalog = try loader.service.listMeasurementCatalog(includeSourceOnly: false, rootURL: rootURL)
                return ThreeOmegaBatchOverview.build(
                    entries: catalog.datasets,
                    recentImportSourceIDs: recentImportSourceIDs,
                    requestedScope: requestedScope
                ) { entry in
                    try loader.service.resolveMeasurementInput(datasetID: entry.datasetID, rootURL: rootURL)
                }
            }) ?? ThreeOmegaBatchOverview.Snapshot(activeScope: .merged, scopeChoices: [], rows: [])
        }.value
    }
}
