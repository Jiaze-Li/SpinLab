import AnalysisSymmetry
import Foundation

extension SymmetryReport: AnalysisToolReport {}

/// The check of `tool symmetry`: every point is held against the Dataset it names: R_AHE of one harmonic by one method, one Sample,
/// one measurement condition, the angle and name of the device, and the rule for half a turn that the harmonic has. What kind of value
/// it is, SpinLab finds out from the numbers themselves, so nobody has to say it.
struct SymmetryCheck: AnalysisToolCheck {
    let tool = "symmetry"
    let idPrefix = "sym"

    /// A value typed with fewer digits is still the same value.
    private static let valueTolerance = 1e-4
    private static let angleToleranceDeg = 0.5

    func calculatedAgain(_ kept: SymmetryReport) throws -> SymmetryReport { try SymmetryTool.run(kept.input) }

    func checked(_ report: SymmetryReport, in library: AnalysisToolLibrary) throws -> ResearchToolResult {
        let points = report.input.points
        let sources = points.compactMap(\.source)
        guard sources.count == points.count else {
            throw AnalysisToolRefusal("a point names no Dataset in `source`, so SpinLab cannot check where its value comes from. Describe such a result in the text")
        }
        let uid = try library.sample(of: sources)
        let sweeps = Dictionary(grouping: try ThreeOmegaReadOnlyAnalysis.run(selection: .init(sampleUIDs: [uid]), rootURL: library.rootURL, service: library.assets).sweeps, by: \.datasetID)
        let matching = SymmetryValues.Kind.all.filter { kind in
            points.allSatisfy { point in
                guard let value = kind.value(in: sweeps[point.source ?? ""] ?? []) else { return false }
                return abs(value - point.value) <= Self.valueTolerance * abs(value)
            }
        }
        guard let found = matching.first else {
            throw AnalysisToolRefusal("its values are not the R_AHE (in Ω, one harmonic, HFE or WA) that SpinLab reads today from the Datasets it names. If a Dataset was corrected since, run the tool again on today's values. SpinLab can check only R_AHE so far; describe another result in the text")
        }
        // What half a turn does follows from the harmonic, so a result calculated without it, or with the other rule, is a wrong one.
        let kinds = matching.filter { $0.halfTurn == report.input.halfTurn }
        guard let kind = kinds.first else {
            throw AnalysisToolRefusal("R_AHE(\(found.harmonic)ω) at θ and θ+180° is one measurement (`halfTurn`: \(found.halfTurn.rawValue)), and this result was calculated \(report.input.halfTurn.map { "with \($0.rawValue)" } ?? "without saying so"). Run tool symmetry --sample, which sets it, and use the new id")
        }
        let used = points.compactMap { sweeps[$0.source ?? ""]?.min { $0.harmonic < $1.harmonic } }
        for (point, sweep) in zip(points, used) {
            guard let angle = sweep.deviceAngleDeg, abs((point.angleDeg - angle).remainder(dividingBy: 360)) <= Self.angleToleranceDeg else {
                throw AnalysisToolRefusal("Dataset \(sweep.datasetID) is device \(sweep.device), not \(String(format: "%g", point.angleDeg))°")
            }
            if let device = point.device, device != sweep.device { throw AnalysisToolRefusal("Dataset \(sweep.datasetID) is device \(sweep.device), not \(device)") }
        }
        guard let reference = used.first, used.allSatisfy({ SymmetryValues.sameCondition($0, reference) }) else {
            throw AnalysisToolRefusal("its points were not all measured at one temperature, current and frequency")
        }
        // Values that were there and not used: a choice among repeats can make a symmetry, so the reader gets to know.
        let unused = sweeps.filter { datasetID, sweeps in
            guard !sources.contains(datasetID), let sweep = sweeps.min(by: { $0.harmonic < $1.harmonic }), sweep.deviceAngleDeg != nil else { return false }
            return SymmetryValues.sameCondition(sweep, reference) && kind.value(in: sweeps) != nil
        }.keys.sorted()
        var notes: [String] = []
        if !unused.isEmpty { notes.append("同样条件下还有 \(unused.count) 个值没有用：\(unused.joined(separator: "、"))") }
        // Equal numbers cannot tell which of them was meant.
        if kinds.count > 1 { notes.append("\(kinds.dropFirst().map { "\($0.harmonic)ω \($0.method)" }.joined(separator: "、")) 的值和这里的相同") }
        if report.errorsGiven { notes.append("误差是提交时给的，SpinLab 没有核对") }
        return ResearchToolResult(
            id: report.id, tool: tool, toolVersion: report.toolVersion, sampleUID: uid, sample: library.assets.activeSample(uid, rootURL: library.rootURL)?.displayName,
            quantity: "R_AHE", harmonic: kind.harmonic, method: kind.method, unit: "Ω", temperatureK: reference.temperatureK,
            currentRmsA: reference.currentRmsA, frequencyHz: reference.frequencyHz, state: report.state.rawValue, summary: report.summary,
            points: zip(points, used).map { point, sweep in
                .init(angleDeg: point.angleDeg, value: point.value, error: point.error, device: sweep.device,
                      dataset: .init(id: sweep.datasetID, revision: sweep.datasetRevision))
            },
            notes: notes
        )
    }
}
