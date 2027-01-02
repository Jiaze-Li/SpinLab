import Foundation

/// Makes a tool result part of a research update. The agent gives only the id. SpinLab calculates the result again from the
/// kept points and holds every point against the Dataset it names: R_AHE of one harmonic by one method, one Sample and one
/// measurement condition. What kind of value it is, SpinLab finds out from the numbers themselves, so nobody has to say it.
struct AnalysisToolPublication {
    typealias Sweep = ThreeOmegaReadOnlyAnalysis.Sweep

    var store = AnalysisToolResults()
    let rootURL: URL
    let assets: LibraryAssetService

    /// A value typed with fewer digits is still the same value.
    private static let valueTolerance = 1e-4
    private static let angleToleranceDeg = 0.5

    private struct Kind { var harmonic: Int; var method: String }
    private static let kinds = (1...3).flatMap { harmonic in ["HFE", "WA"].map { Kind(harmonic: harmonic, method: $0) } }

    func results(_ ids: [String]) throws -> (results: [ResearchToolResult], problems: [String]) {
        var results: [ResearchToolResult] = [], problems: [String] = []
        if Set(ids).count < ids.count { problems.append("toolResults names an id twice.") }
        for id in ids {
            switch try result(id) {
            case let .success(result): results.append(result)
            case let .failure(refusal): problems.append("Tool result \(id): \(refusal.why)")
            }
        }
        return (results, problems)
    }

    private struct Refusal: Error { var why: String }

    private func result(_ id: String) throws -> Result<ResearchToolResult, Refusal> {
        func refuse(_ why: String) -> Result<ResearchToolResult, Refusal> { .failure(Refusal(why: why)) }
        let kept: SymmetryReport
        do { kept = try store.load(id) } catch { return refuse(error.localizedDescription) }
        let report = try SymmetryTool.run(kept.input)
        guard report == kept else { return refuse("the tool gives another answer for the same points today: its version changed, or the kept file was edited. Run the tool again and use the new id") }
        let points = report.input.points
        let sources = points.compactMap(\.source)
        guard sources.count == points.count else {
            return refuse("a point names no Dataset in `source`, so SpinLab cannot check where its value comes from. Describe such a result in the text")
        }
        let uids = Set(try Set(sources).map { datasetID in
            try assets.listMeasurementCatalog(query: .init(datasetID: datasetID), includeSourceOnly: false, rootURL: rootURL).datasets.first?.sampleUID
        })
        guard uids.count == 1, let first = uids.first, let uid = first else {
            return refuse("its Datasets are not all in this Library under one Sample")
        }
        let sweeps = Dictionary(grouping: try ThreeOmegaReadOnlyAnalysis.run(selection: .init(sampleUIDs: [uid]), rootURL: rootURL, service: assets).sweeps, by: \.datasetID)
        let kinds = Self.kinds.filter { kind in
            points.allSatisfy { point in
                guard let value = Self.value(kind, in: sweeps[point.source ?? ""] ?? []) else { return false }
                return abs(value - point.value) <= Self.valueTolerance * abs(value)
            }
        }
        guard let kind = kinds.first else {
            return refuse("its values are not the R_AHE (in Ω, one harmonic, HFE or WA) that SpinLab reads today from the Datasets it names. If a Dataset was corrected since, run the tool again on today's values. SpinLab can check only R_AHE so far; describe another result in the text")
        }
        let used = points.compactMap { sweeps[$0.source ?? ""]?.min { $0.harmonic < $1.harmonic } }
        for (point, sweep) in zip(points, used) {
            guard let angle = sweep.deviceAngleDeg, abs((point.angleDeg - angle).remainder(dividingBy: 360)) <= Self.angleToleranceDeg else {
                return refuse("Dataset \(sweep.datasetID) is device \(sweep.device), not \(String(format: "%g", point.angleDeg))°")
            }
        }
        guard let reference = used.first, used.allSatisfy({ Self.sameCondition($0, reference) }) else {
            return refuse("its points were not all measured at one temperature, current and frequency")
        }
        // Values that were there and not used: a choice among repeats can make a symmetry, so the reader gets to know.
        let unused = sweeps.filter { datasetID, sweeps in
            guard !sources.contains(datasetID), let sweep = sweeps.min(by: { $0.harmonic < $1.harmonic }), sweep.deviceAngleDeg != nil else { return false }
            return Self.sameCondition(sweep, reference) && Self.value(kind, in: sweeps) != nil
        }.keys.sorted()
        var notes: [String] = []
        if !unused.isEmpty { notes.append("同样条件下还有 \(unused.count) 个值没有用：\(unused.joined(separator: "、"))") }
        // Equal numbers cannot tell which of them was meant.
        if kinds.count > 1 { notes.append("\(kinds.dropFirst().map { "\($0.harmonic)ω \($0.method)" }.joined(separator: "、")) 的值和这里的相同") }
        if report.errorsGiven { notes.append("误差是提交时给的，SpinLab 没有核对") }
        return .success(ResearchToolResult(
            id: report.id, tool: "symmetry", toolVersion: report.toolVersion, sampleUID: uid, sample: assets.activeSample(uid, rootURL: rootURL)?.displayName,
            quantity: "R_AHE", harmonic: kind.harmonic, method: kind.method, unit: "Ω", temperatureK: reference.temperatureK,
            currentRmsA: reference.currentRmsA, frequencyHz: reference.frequencyHz, state: report.state.rawValue, summary: report.summary,
            points: zip(points, used).map { point, sweep in
                .init(angleDeg: point.angleDeg, value: point.value, error: point.error, device: sweep.device,
                      dataset: .init(id: sweep.datasetID, revision: sweep.datasetRevision))
            },
            notes: notes
        ))
    }

    /// As `analyze run` gives it: the 1ω value comes from the sweep of the lowest harmonic, and only when all used the same rows.
    private static func value(_ kind: Kind, in sweeps: [Sweep]) -> Double? {
        if kind.harmonic == 1 {
            guard Set(sweeps.map(\.omittedRows)).count == 1, let sweep = sweeps.min(by: { $0.harmonic < $1.harmonic }) else { return nil }
            return kind.method == "HFE" ? sweep.rahe1omegaHFEOhm : sweep.rahe1omegaWAOhm
        }
        let sweep = sweeps.first { $0.harmonic == kind.harmonic }
        return kind.method == "HFE" ? sweep?.raheHFEOhm : sweep?.raheWAOhm
    }

    /// Measured alike, by the limits SpinLab compares devices with.
    private static func sameCondition(_ a: Sweep, _ b: Sweep) -> Bool {
        let limits = ThreeOmegaSampleComparison.Settings()
        func close(_ x: Double, _ y: Double, _ part: Double) -> Bool { abs(x - y) <= part * max(abs(x), abs(y)) }
        let sameFrequency = switch (a.frequencyHz, b.frequencyHz) {
        case let (x?, y?): close(x, y, limits.frequencyRelativeTolerance)
        case (nil, nil): true
        default: false
        }
        return abs(a.temperatureK - b.temperatureK) <= limits.temperatureToleranceK
            && close(abs(a.currentRmsA), abs(b.currentRmsA), limits.currentRelativeTolerance) && sameFrequency
    }
}

extension ThreeOmegaResearchEvidence.Filling {
    func toolResults(_ ids: [String], rootURL: URL, assets: LibraryAssetService) throws -> (results: [ResearchToolResult], problems: [String]) {
        try AnalysisToolPublication(store: toolResultsFolder.map { AnalysisToolResults(folder: $0) } ?? AnalysisToolResults(), rootURL: rootURL, assets: assets).results(ids)
    }
}
