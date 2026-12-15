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

    struct HarmonicDelta: Equatable, Sendable {
        /// (highAngle - lowAngle) in nV when each angle has a single measurement. Nil when not comparable, missing,
        /// or when repeats are present (repeats are kept side-by-side and never averaged automatically).
        let deltaNV: Double?
        let repeatCount: Int
        let available: Bool
        var lowAngleValuesNV: [Double] = []
        var highAngleValuesNV: [Double] = []
        /// Actual crystal angles (degrees) present in this harmonic/method group, matching the computed delta/values.
        var anglesDeg: [Double] = []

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
            var sweeps3: [ThreeOmegaFieldSweepResult] = []
            var sweeps2: [ThreeOmegaFieldSweepResult] = []
            var hasQuadY = false
            var devices = Set<String>()
            var missing2Count = 0
            var missing3Count = 0

            for entry in sampleEntries {
                let confirmed = entry.conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value)
                if let dev = TypedConditionAccessor.deviceName(conditions: confirmed) {
                    devices.insert(SampleDeviceKey(conditionText: dev)?.canonical ?? dev)
                }
                guard let resolved = try? resolve(entry) else { continue }
                if let r3 = try? reader.read(resolved, harmonic: 3) {
                    var fitted = fitter.process(signals: r3.signals)
                    fitted.standardInput = r3.input
                    fitted.sourceFilePath = entry.datasetID
                    sweeps3.append(fitted)
                    if r3.warnings.contains(where: { $0.contains("quadrature Y") }) { hasQuadY = true }
                } else {
                    missing3Count += 1
                }
                if let r2 = try? reader.read(resolved, harmonic: 2) {
                    var fitted = fitter.process(signals: r2.signals)
                    fitted.standardInput = r2.input
                    fitted.sourceFilePath = entry.datasetID
                    sweeps2.append(fitted)
                    if r2.warnings.contains(where: { $0.contains("quadrature Y") }) { hasQuadY = true }
                } else {
                    missing2Count += 1
                }
            }

            let cmp3WA = ThreeOmegaSampleComparison.compute(sweeps: sweeps3, quantity: .rahe3omega, method: .window)
            let cmp3HFE = ThreeOmegaSampleComparison.compute(sweeps: sweeps3, quantity: .rahe3omega, method: .highField)
            let cmp2WA = ThreeOmegaSampleComparison.compute(sweeps: sweeps2, quantity: .rahe3omega, method: .window)
            let cmp2HFE = ThreeOmegaSampleComparison.compute(sweeps: sweeps2, quantity: .rahe3omega, method: .highField)

            let allComparisons = [cmp3WA, cmp3HFE, cmp2WA, cmp2HFE]
            let refSettings = cmp3WA.settings
            let hasMultipleCurrents = allComparisons.contains(where: \.hasMultipleCurrents)
            let hasMultipleFrequencies = allComparisons.contains(where: \.hasMultipleFrequencies)
            let unionGroups = mergeConditionGroups(
                from: allComparisons.flatMap { $0.comparableGroups + $0.notComparableGroups },
                settings: refSettings
            )

            var conditions: [ConditionRow] = []
            var anyRepeats = false

            for group in unionGroups.sorted(by: { ($0.temperatureK, $0.currentA, $0.frequencyHz ?? -1) < ($1.temperatureK, $1.currentA, $1.frequencyHz ?? -1) }) {
                let condLabel = formatConditionLabel(
                    group,
                    hasMultipleCurrents: hasMultipleCurrents,
                    hasMultipleFrequencies: hasMultipleFrequencies
                )
                let angles = group.distinctAngles
                let isComparable = angles.count >= 2
                let angleSummary = formatAngleSummary(angles)

                let d3WA = extractDelta(in: cmp3WA, matching: group)
                let d3HFE = extractDelta(in: cmp3HFE, matching: group)
                let d2WA = extractDelta(in: cmp2WA, matching: group)
                let d2HFE = extractDelta(in: cmp2HFE, matching: group)

                let maxRepeats = max(d3WA.repeatCount, d3HFE.repeatCount, d2WA.repeatCount, d2HFE.repeatCount)
                if maxRepeats > 0 { anyRepeats = true }

                var flags: [String] = []
                if !isComparable {
                    flags.append(group.devicesWithAngle.count >= 2 ? "same angle" : "single direction")
                }
                if maxRepeats > 0 { flags.append("repeats") }
                if !d2WA.available && !d2HFE.available { flags.append("no 2ω") }
                if !d3WA.available && !d3HFE.available { flags.append("no 3ω") }

                conditions.append(ConditionRow(
                    id: "\(sampleKey)|\(condLabel)|\(angleSummary)",
                    conditionLabel: condLabel,
                    angleSummary: angleSummary,
                    threeOmegaWA: d3WA,
                    threeOmegaHFE: d3HFE,
                    twoOmegaWA: d2WA,
                    twoOmegaHFE: d2HFE,
                    flags: flags
                ))
            }

            var statusParts: [String] = []
            if missing2Count > 0 && sweeps2.isEmpty { statusParts.append("2ω not recorded") }
            if missing3Count > 0 && sweeps3.isEmpty { statusParts.append("3ω not recorded") }
            if hasQuadY { statusParts.append("check 2ω/3ω Y phase") }

            return SampleRow(
                sampleKey: sampleKey,
                sampleName: sampleName,
                deviceLabels: devices.sorted(),
                sourceIDs: Set(sampleEntries.map(\.sourceID)),
                conditions: conditions,
                hasRepeats: anyRepeats,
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

    private static func formatConditionLabel(
        _ group: ThreeOmegaSampleComparison.Group,
        hasMultipleCurrents: Bool,
        hasMultipleFrequencies: Bool
    ) -> String {
        var t = String(format: "%g K", (group.temperatureK * 10).rounded() / 10)
        let range = group.temperatureRangeK
        if range.upperBound - range.lowerBound > 0.05 {
            t += String(format: " (%g–%g K)", (range.lowerBound * 100).rounded() / 100, (range.upperBound * 100).rounded() / 100)
        }
        var parts = [t]
        if hasMultipleCurrents { parts.append(ThreeOmegaSampleComparison.currentText(group.currentA)) }
        if hasMultipleFrequencies { parts.append(ThreeOmegaSampleComparison.frequencyText(group.frequencyHz)) }
        return parts.joined(separator: ", ")
    }

    private static func mergeConditionGroups(
        from allGroups: [ThreeOmegaSampleComparison.Group],
        settings: ThreeOmegaSampleComparison.Settings
    ) -> [ThreeOmegaSampleComparison.Group] {
        var merged: [ThreeOmegaSampleComparison.Group] = []
        for candidate in allGroups.sorted(by: { ($0.temperatureK, $0.currentA, $0.frequencyHz ?? -1) < ($1.temperatureK, $1.currentA, $1.frequencyHz ?? -1) }) {
            if let idx = merged.firstIndex(where: { existing in
                abs(existing.temperatureK - candidate.temperatureK) <= settings.temperatureToleranceK &&
                abs(existing.currentA - candidate.currentA) <= settings.currentRelativeTolerance * max(abs(existing.currentA), 1e-12) &&
                frequenciesMatch(existing.frequencyHz, candidate.frequencyHz, tol: settings.frequencyRelativeTolerance)
            }) {
                var existingPoints = merged[idx].points
                let seen = Set(existingPoints.map { "\($0.sourceRef)|\($0.device)|\($0.temperatureK)" })
                for p in candidate.points where !seen.contains("\(p.sourceRef)|\(p.device)|\(p.temperatureK)") {
                    existingPoints.append(p)
                }
                let freqs = existingPoints.compactMap(\.frequencyHz)
                merged[idx] = ThreeOmegaSampleComparison.Group(
                    temperatureK: existingPoints.map(\.temperatureK).reduce(0, +) / Double(max(existingPoints.count, 1)),
                    currentA: existingPoints.map(\.currentA).reduce(0, +) / Double(max(existingPoints.count, 1)),
                    frequencyHz: freqs.isEmpty ? nil : freqs.reduce(0, +) / Double(freqs.count),
                    points: existingPoints
                )
            } else {
                merged.append(candidate)
            }
        }
        return merged
    }

    private static func extractDelta(
        in result: ThreeOmegaSampleComparison.Result,
        matching target: ThreeOmegaSampleComparison.Group
    ) -> HarmonicDelta {
        let all = result.comparableGroups + result.notComparableGroups
        guard let group = all.first(where: { candidate in
            abs(candidate.temperatureK - target.temperatureK) <= result.settings.temperatureToleranceK &&
            abs(candidate.currentA - target.currentA) <= result.settings.currentRelativeTolerance * max(abs(target.currentA), 1e-12) &&
            frequenciesMatch(candidate.frequencyHz, target.frequencyHz, tol: result.settings.frequencyRelativeTolerance)
        }) else {
            return HarmonicDelta(deltaNV: nil, repeatCount: 0, available: false)
        }

        let repeatCount = (result.repeatsByGroup[group] ?? []).count
        let angles = group.distinctAngles
        guard angles.count >= 2, let lo = angles.first, let hi = angles.last else {
            return HarmonicDelta(deltaNV: nil, repeatCount: repeatCount, available: true, anglesDeg: angles)
        }
        let loVals = group.points.filter { abs(($0.angle ?? -999) - lo) < 0.05 }.map { $0.value * $0.currentA * 1e9 }
        let hiVals = group.points.filter { abs(($0.angle ?? -999) - hi) < 0.05 }.map { $0.value * $0.currentA * 1e9 }
        guard !loVals.isEmpty, !hiVals.isEmpty else {
            return HarmonicDelta(deltaNV: nil, repeatCount: repeatCount, available: true, anglesDeg: angles)
        }
        // Keep repeated measurements side-by-side; never average them automatically.
        if loVals.count > 1 || hiVals.count > 1 {
            return HarmonicDelta(
                deltaNV: nil,
                repeatCount: max(repeatCount, max(loVals.count, hiVals.count) - 1),
                available: true,
                lowAngleValuesNV: loVals,
                highAngleValuesNV: hiVals,
                anglesDeg: angles
            )
        }
        return HarmonicDelta(
            deltaNV: hiVals[0] - loVals[0],
            repeatCount: repeatCount,
            available: true,
            lowAngleValuesNV: loVals,
            highAngleValuesNV: hiVals,
            anglesDeg: angles
        )
    }

    private static func frequenciesMatch(_ a: Double?, _ b: Double?, tol: Double) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return abs(x - y) <= tol * max(abs(y), 1e-12)
        default: return false
        }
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
