import Analyses
import AnalysisCommon
import Foundation

/// Makes the results of analysis tools part of a research update, in the same way for every tool. The agent gives only the ids. SpinLab
/// calculates each result again from the kept input and holds every value against the Dataset it names: the quantity, harmonic and
/// method, the angle and name of the device, temperature, current and frequency. What it cannot compare it refuses.
struct AnalysisToolPublication {
    /// Why a result may not stand as SpinLab's calculation, in words for the agent that handed it in.
    struct Refusal: LocalizedError, Equatable {
        var errorDescription: String?
        init(_ why: String) { errorDescription = why }
    }

    /// A value typed with fewer digits is still the same value.
    private static let valueTolerance = 1e-4, angleToleranceDeg = 0.5, temperatureToleranceK = 0.1

    var store = AnalysisToolResults()
    let rootURL: URL
    let assets: LibraryAssetService
    var tools = Analyses.all

    func results(_ ids: [String]) throws -> (results: [ResearchToolResult], problems: [String]) {
        var results: [ResearchToolResult] = [], problems: [String] = []
        if Set(ids).count < ids.count { problems.append("toolResults names an id twice.") }
        for id in ids {
            do { results.append(try result(id)) } catch let refusal as Refusal {
                problems.append("Tool result \(id): \(refusal.localizedDescription)")
            }
        }
        return (results, problems)
    }

    private func result(_ id: String) throws -> ResearchToolResult {
        let kept: AnalysisToolResult
        do { kept = try store.load(id) } catch { throw Refusal(error.localizedDescription) }
        guard let tool = tools.first(where: { $0.name == kept.report.tool }) else { throw Refusal("SpinLab has no analysis called \(kept.report.tool)") }
        let result: AnalysisToolResult
        do { result = try .init(tool.run(kept.report.input)) } catch { throw Refusal("the tool does not take its kept input any more: \(error.localizedDescription). Run the tool again and use the new id") }
        guard result == kept else {
            throw Refusal("the tool gives another answer for the same points today: its version changed, or the kept file was edited. Run the tool again and use the new id")
        }
        return try checked(result, of: tool)
    }

    private func checked(_ result: AnalysisToolResult, of tool: AnalysisTool) throws -> ResearchToolResult {
        let report = result.report
        let points = report.input.points, axis = tool.values.along
        guard points.allSatisfy({ $0.source != nil }) else {
            throw Refusal("a point names no Dataset in `source`, so SpinLab cannot check where its value comes from. Describe such a result in the text")
        }
        let sources = Set(points.compactMap(\.source))
        let uids = Set(try sources.map { try assets.listMeasurementCatalog(query: .init(datasetID: $0), includeSourceOnly: false, rootURL: rootURL).datasets.first?.sampleUID })
        guard uids.count == 1, let uid = uids.first ?? nil else { throw Refusal("its Datasets are not all in this Library under one Sample") }
        let sweeps = Dictionary(grouping: try ThreeOmegaReadOnlyAnalysis.run(selection: .init(sampleUIDs: [uid]), rootURL: rootURL, service: assets).sweeps, by: \.datasetID)
        let used = try points.map { try compared($0, with: sweeps[$0.source ?? ""] ?? []) }
        let (reference, method) = (used[0], points[0].method ?? "")
        guard used.allSatisfy({ AnalysisValues.sameCondition($0, reference, but: axis) }), points.allSatisfy({ $0.method == method }) else {
            throw Refusal("its points were not all measured and read alike but for the \(axis.rawValue)")
        }
        // Values that were there and not used: a choice can make a result, so the reader gets to know.
        let harmonics = Set(points.compactMap(\.harmonic)).sorted()
        let unused = sweeps.filter { datasetID, sweeps in
            guard !sources.contains(datasetID), let sweep = AnalysisValues.first(sweeps), axis != .angle || sweep.deviceAngleDeg != nil else { return false }
            return AnalysisValues.sameCondition(sweep, reference, but: axis) && harmonics.allSatisfy { AnalysisValues.value($0, method, in: sweeps) != nil }
        }.keys.sorted()
        var notes: [String] = []
        if !unused.isEmpty { notes.append("同样条件下还有 \(unused.count) 个值没有用：\(unused.joined(separator: "、"))") }
        if points.contains(where: { $0.error != nil }) { notes.append("误差是提交时给的，SpinLab 没有核对") }
        let one = harmonics.count == 1
        return ResearchToolResult(
            id: result.id, tool: tool.name, title: tool.title, toolVersion: report.toolVersion, sampleUID: uid, sample: assets.activeSample(uid, rootURL: rootURL)?.displayName,
            quantity: AnalysisValues.quantity, harmonic: one ? harmonics[0] : nil, method: method, unit: AnalysisValues.unit,
            temperatureK: axis == .temperature ? nil : reference.temperatureK, currentRmsA: reference.currentRmsA, frequencyHz: reference.frequencyHz,
            state: report.state, summary: report.summary,
            points: zip(points, used).map { point, sweep in
                .init(angleDeg: sweep.deviceAngleDeg, temperatureK: axis == .temperature ? sweep.temperatureK : nil, harmonic: one ? nil : point.harmonic,
                      value: point.value, error: point.error, device: sweep.device, dataset: .init(id: sweep.datasetID, revision: sweep.datasetRevision))
            },
            notes: notes, sources: report.sources.map { "\($0.formula)（\($0.paper)，doi:\($0.doi)）" }
        )
    }

    /// The Dataset as SpinLab reads it today, when the point is what it says.
    private func compared(_ point: AnalysisPoint, with sweeps: [AnalysisValues.Sweep]) throws -> AnalysisValues.Sweep {
        guard let sweep = AnalysisValues.first(sweeps) else { throw Refusal("Dataset \(point.source ?? "") gives no value SpinLab can read today") }
        guard point.quantity == AnalysisValues.quantity, let harmonic = point.harmonic, let method = point.method, AnalysisValues.methods.contains(method) else {
            throw Refusal("a point does not say that it is \(AnalysisValues.quantity), of which `harmonic` and by which `method`. SpinLab can check nothing else so far; describe another result in the text, or run the tool with --sample, which says it")
        }
        let id = sweep.datasetID
        guard let value = AnalysisValues.value(harmonic, method, in: sweeps), abs(value - point.value) <= Self.valueTolerance * abs(value) else {
            throw Refusal("its value for Dataset \(id) is not the R_AHE(\(harmonic)ω) \(method) in Ω that SpinLab reads today. If the Dataset was corrected since, run the tool again on today's values")
        }
        if let angle = point.angleDeg {
            guard let found = sweep.deviceAngleDeg, abs((angle - found).remainder(dividingBy: 360)) <= Self.angleToleranceDeg else { throw Refusal("Dataset \(id) is device \(sweep.device), not \(String(format: "%g", angle))°") }
        }
        if let device = point.device, device != sweep.device { throw Refusal("Dataset \(id) is device \(sweep.device), not \(device)") }
        func check(_ said: Double?, _ found: Double?, within tolerance: Double, _ what: String) throws {
            guard let said else { return }
            guard let found, abs(said - found) <= tolerance else { throw Refusal("Dataset \(id) was measured at \(found.map { String(format: "%g", $0) } ?? "an unknown") \(what), not \(String(format: "%g", said))") }
        }
        try check(point.temperatureK, sweep.temperatureK, within: Self.temperatureToleranceK, "K")
        try check(point.currentRmsA, abs(sweep.currentRmsA), within: Self.valueTolerance * abs(sweep.currentRmsA), "A")
        try check(point.frequencyHz, sweep.frequencyHz, within: Self.valueTolerance * (sweep.frequencyHz ?? 0), "Hz")
        return sweep
    }
}

extension ThreeOmegaResearchEvidence.Filling {
    func toolResults(_ ids: [String], rootURL: URL, assets: LibraryAssetService) throws -> (results: [ResearchToolResult], problems: [String]) {
        try AnalysisToolPublication(store: toolResultsFolder.map { AnalysisToolResults(folder: $0) } ?? AnalysisToolResults(), rootURL: rootURL, assets: assets).results(ids)
    }
}
