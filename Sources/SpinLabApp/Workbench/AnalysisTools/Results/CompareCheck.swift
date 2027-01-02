import Foundation

extension CompareReport: AnalysisToolReport {}

/// The check of `tool compare`: verifies every entry against its Dataset in the Library, enforces shared substrate,
/// harmonic, excitation (current and frequency), and temperature comparability when comparing a growth variable.
struct CompareCheck: AnalysisToolCheck {
    let tool = "compare"
    let idPrefix = "cmp"

    private static let valueTolerance = 1e-4
    private static let zeroTolerance = 1e-12

    func calculatedAgain(_ kept: CompareReport) throws -> CompareReport {
        try CompareTool.run(kept.input)
    }

    func checked(_ report: CompareReport, in library: AnalysisToolLibrary) throws -> ResearchToolResult {
        guard report.state == .compared else {
            throw AnalysisToolRefusal("a comparison with fewer than two groups cannot be published as a comparison result")
        }
        guard let harmonic = report.input.harmonic, (1...3).contains(harmonic) else {
            throw AnalysisToolRefusal("comparison result must specify a harmonic (1, 2, or 3) so SpinLab can verify its values")
        }

        let flatEntries: [(group: CompareInput.Group, entry: CompareInput.Entry)] = report.input.groups.flatMap { group in
            group.entries.map { (group, $0) }
        }
        guard !flatEntries.isEmpty else {
            throw AnalysisToolRefusal("comparison result contains no entries")
        }

        var sampleUIDs: [String] = []
        var datasetToEntry: [String: CompareInput.Entry] = [:]
        for item in flatEntries {
            guard let source = item.entry.source, !source.isEmpty else {
                throw AnalysisToolRefusal("an entry in group \(item.group.label) names no Dataset in `source`")
            }
            guard let uid = item.entry.sampleUID, !uid.isEmpty else {
                throw AnalysisToolRefusal("an entry in group \(item.group.label) names no `sampleUID`")
            }
            guard let catalogEntry = try library.entry(source), catalogEntry.sampleUID == uid else {
                throw AnalysisToolRefusal("Dataset \(source) is not in this Library under Sample \(uid)")
            }
            sampleUIDs.append(uid)
            datasetToEntry[source] = item.entry
        }

        let uniqueUIDs = Array(Set(sampleUIDs)).sorted()
        var substrates = Set<String>()
        var sampleNamesByUID: [String: String] = [:]
        for uid in uniqueUIDs {
            guard let sample = library.assets.activeSample(uid, rootURL: library.rootURL) else {
                throw AnalysisToolRefusal("Sample \(uid) is not active in this Library")
            }
            let normalized = sample.substrateDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else {
                throw AnalysisToolRefusal("Sample \(sample.displayName) has no recorded substrate; comparability cannot be verified")
            }
            substrates.insert(normalized)
            sampleNamesByUID[uid] = sample.displayName
        }
        guard substrates.count == 1, let sharedSubstrate = substrates.first else {
            throw AnalysisToolRefusal("samples do not share one substrate (\(substrates.sorted().joined(separator: ", ")))")
        }

        let analysis = try ThreeOmegaReadOnlyAnalysis.run(
            selection: .init(sampleUIDs: uniqueUIDs),
            rootURL: library.rootURL,
            service: library.assets
        )
        let sweepsByDataset = Dictionary(grouping: analysis.sweeps, by: \.datasetID)

        let quantity = report.input.quantity
        let method = report.input.method ?? (quantity == "R_AHE" ? "HFE" : nil)
        let isTemperatureComparison = Self.isTemperatureVariable(report.input.variable)
        let limits = ThreeOmegaSampleComparison.Settings()

        var verifiedSweeps: [(group: CompareInput.Group, entry: CompareInput.Entry, sweep: ThreeOmegaReadOnlyAnalysis.Sweep)] = []
        for item in flatEntries {
            guard let source = item.entry.source, let uid = item.entry.sampleUID else { continue }
            let sweeps = (sweepsByDataset[source] ?? []).filter { $0.sampleUID == uid }
            guard let selectedSweep = Self.sweep(forHarmonic: harmonic, in: sweeps) else {
                throw AnalysisToolRefusal("Dataset \(source) has no \(harmonic)ω sweep in this Library")
            }
            guard let freshValue = Self.value(quantity: quantity, harmonic: harmonic, method: method, in: sweeps) else {
                throw AnalysisToolRefusal("Dataset \(source) does not provide \(quantity)(\(harmonic)ω)\(method.map { " \($0)" } ?? "") today")
            }
            let diff = abs(freshValue - item.entry.value)
            let allowed = max(Self.zeroTolerance, Self.valueTolerance * max(abs(freshValue), abs(item.entry.value)))
            guard diff <= allowed else {
                throw AnalysisToolRefusal("Dataset \(source) value \(item.entry.value) differs from SpinLab's current value \(freshValue)")
            }
            verifiedSweeps.append((item.group, item.entry, selectedSweep))
        }

        guard let reference = verifiedSweeps.first?.sweep else {
            throw AnalysisToolRefusal("comparison result has no verified sweeps")
        }
        for (_, _, sweep) in verifiedSweeps {
            func close(_ x: Double, _ y: Double, _ part: Double) -> Bool {
                abs(x - y) <= part * max(abs(x), abs(y))
            }
            guard close(abs(sweep.currentRmsA), abs(reference.currentRmsA), limits.currentRelativeTolerance) else {
                throw AnalysisToolRefusal("Dataset \(sweep.datasetID) current (\(sweep.currentRmsA) A) does not match \(reference.currentRmsA) A")
            }
            let sameFreq = switch (sweep.frequencyHz, reference.frequencyHz) {
            case let (a?, b?): close(a, b, limits.frequencyRelativeTolerance)
            case (nil, nil): true
            default: false
            }
            guard sameFreq else {
                throw AnalysisToolRefusal("Dataset \(sweep.datasetID) frequency does not match \(reference.datasetID)")
            }
            if !isTemperatureComparison {
                guard abs(sweep.temperatureK - reference.temperatureK) <= limits.temperatureToleranceK else {
                    throw AnalysisToolRefusal("Dataset \(sweep.datasetID) temperature (\(sweep.temperatureK) K) does not match \(reference.temperatureK) K")
                }
            }
        }

        let meanTemp = verifiedSweeps.map { $0.sweep.temperatureK }.reduce(0, +) / Double(verifiedSweeps.count)
        let meanCurrent = verifiedSweeps.map { abs($0.sweep.currentRmsA) }.reduce(0, +) / Double(verifiedSweeps.count)

        let points: [ResearchToolResult.Point] = verifiedSweeps.map { group, entry, sweep in
            ResearchToolResult.Point(
                angleDeg: sweep.deviceAngleDeg ?? entry.angleDeg ?? 0,
                value: entry.value,
                error: entry.error,
                device: sweep.device,
                dataset: .init(id: sweep.datasetID, revision: sweep.datasetRevision),
                sampleUID: sweep.sampleUID,
                sample: sampleNamesByUID[sweep.sampleUID] ?? entry.sample,
                groupLabel: group.label,
                variableValue: group.variableValue
            )
        }

        return ResearchToolResult(
            id: report.id,
            tool: tool,
            toolVersion: report.toolVersion,
            sampleUID: uniqueUIDs[0],
            sample: uniqueUIDs.count == 1 ? sampleNamesByUID[uniqueUIDs[0]] : "\(uniqueUIDs.count) samples",
            quantity: quantity,
            harmonic: harmonic,
            method: method ?? "processed",
            unit: report.input.quantityUnit,
            temperatureK: meanTemp,
            currentRmsA: meanCurrent,
            frequencyHz: reference.frequencyHz,
            state: report.state.rawValue,
            summary: report.summary,
            points: points,
            notes: report.warnings,
            sampleUIDs: uniqueUIDs,
            comparisonVariable: report.input.variable,
            comparisonVariableUnit: report.input.variableUnit,
            substrate: sharedSubstrate
        )
    }

    static func isTemperatureVariable(_ name: String) -> Bool {
        let lowered = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered == "temperature" || lowered == "temperaturek" || lowered == "t"
    }

    static func sweep(forHarmonic harmonic: Int, in sweeps: [ThreeOmegaReadOnlyAnalysis.Sweep]) -> ThreeOmegaReadOnlyAnalysis.Sweep? {
        if harmonic == 1 {
            return sweeps.min { $0.harmonic < $1.harmonic }
        }
        return sweeps.first { $0.harmonic == harmonic }
    }

    static func value(quantity: String, harmonic: Int, method: String?, in sweeps: [ThreeOmegaReadOnlyAnalysis.Sweep]) -> Double? {
        switch quantity {
        case "R_AHE":
            guard let method, SymmetryValues.Kind.methods.contains(method) else { return nil }
            return SymmetryValues.Kind(harmonic: harmonic, method: method).value(in: sweeps)
        case "Hc":
            if harmonic == 1 {
                guard Set(sweeps.map(\.omittedRows)).count == 1 else { return nil }
                return sweeps.min(by: { $0.harmonic < $1.harmonic })?.hc1omegaT
            }
            return sweeps.first(where: { $0.harmonic == harmonic })?.hcT
        default:
            return nil
        }
    }
}
