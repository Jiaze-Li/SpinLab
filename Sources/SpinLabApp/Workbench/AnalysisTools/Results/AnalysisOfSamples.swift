import AnalysisCommon
import Foundation
import SpinLabCore

/// `tool <name> --sample | --topic`: an analysis of what SpinLab has measured, without anybody copying a number. It reads the values
/// the tool takes as `analyze run` gives them, puts the Datasets of one Sample that were measured alike together, asks the tool about
/// each group and lists every value that did not go in, with the reason. Read-only for the Library.
struct AnalysisOfSamples {
    struct Answer: Codable, Equatable, Sendable {
        var schema = "spinlab.analysis-samples/v1"
        var tool: String
        var library: String
        var samples: [Sample]
        var method: String
        var results: [Result]
        /// Values and files that are in no result, each with why.
        var leftOut: [LeftOut]
        var notes: [String]
    }

    struct Sample: Codable, Equatable, Sendable {
        var uid: String
        var name: String
    }

    struct Result: Codable, Equatable, Sendable {
        var id: String
        var sampleUID: String
        var sample: String
        var quantity = AnalysisValues.quantity
        var harmonics: [Int]
        var method: String
        /// The condition the analysis follows is not here: the values have it.
        var temperatureK: Double?
        var device: String?
        var currentRmsA: Double
        var frequencyHz: Double?
        var state: String
        var score: Double?
        /// The tool's own words; with several Samples only the answer, and the rest under the id.
        var summary: [String]
        /// Doubts of the reader about a loop that went in. The value was used.
        var doubts: [String]
    }

    struct LeftOut: Codable, Equatable, Sendable {
        var sampleUID: String
        var datasetID: String?
        var fileName: String?
        var device: String?
        var temperatureK: Double?
        var harmonic: Int?
        var reason: String
    }

    let tool: AnalysisTool
    var store = AnalysisToolResults()
    let rootURL: URL
    let assets: LibraryAssetService
    var method = "HFE"
    /// Empty: every harmonic the tool takes and that was measured.
    var harmonics: [Int] = []
    var temperatureK: Double?

    /// The Samples with this name, uid or Batch, as `analyze list --sample` finds them. A Batch can hold several, on different
    /// substrates; each gets results of its own.
    func samples(named name: String) throws -> [Sample] {
        let catalog = try assets.listMeasurementCatalog(rootURL: rootURL)
        let filter = ThreeOmegaListedRows.Filter(samples: [name])
        var names: [String: String] = [:]
        for entry in catalog.sourceOnly where filter.names(entry.sampleDisplayName, entry.sampleUID, entry.batchID) { names[entry.sampleUID] = entry.sampleDisplayName }
        for entry in catalog.datasets where filter.names(entry.sampleDisplayName, entry.sampleUID, entry.batchID) { names[entry.sampleUID] = entry.sampleDisplayName }
        guard !names.isEmpty else { throw AppError.validation("No Sample or Batch with a measurement is called \(name). samples --query <part of the name> gives the names") }
        return names.map { Sample(uid: $0.key, name: $0.value) }.sorted { ($0.name, $0.uid) < ($1.name, $1.uid) }
    }

    func run(_ samples: [Sample], counting: ((Int, Int) -> Void)? = nil) throws -> Answer {
        let report = try ThreeOmegaReadOnlyAnalysis.run(selection: .init(sampleUIDs: samples.map(\.uid)), rootURL: rootURL, service: assets, counting: counting)
        var answer = Answer(tool: tool.name, library: rootURL.path, samples: samples, method: method, results: [], leftOut: [], notes: [])
        for input in report.inputs where !input.reasons.isEmpty {
            answer.leftOut.append(.init(sampleUID: input.sampleUID ?? "", datasetID: input.datasetID, fileName: input.fileName, device: input.device, reason: input.reasons.joined(separator: " | ")))
        }
        let values = tool.values
        for sample in samples {
            let datasets = Dictionary(grouping: report.sweeps.filter { $0.sampleUID == sample.uid }, by: \.datasetID).sorted { $0.key < $1.key }.map(\.value)
            for group in AnalysisValues.series(datasets, along: values.along) {
                let measured = Set(group.joined().map(\.harmonic)).union([1]).intersection(values.harmonics).sorted()
                for taken in values.together ? [values.harmonics] : (harmonics.isEmpty ? measured : harmonics).map({ [$0] }) {
                    try add(taken, of: group, sample: sample, whole: samples.count == 1, to: &answer)
                }
            }
        }
        answer.results.sort { ($0.sample, $0.harmonics[0], $0.temperatureK ?? 0, $0.device ?? "", $0.currentRmsA) < ($1.sample, $1.harmonics[0], $1.temperatureK ?? 0, $1.device ?? "", $1.currentRmsA) }
        answer.notes = notes(answer)
        return answer
    }

    private func add(_ harmonics: [Int], of group: [[AnalysisValues.Sweep]], sample: Sample, whole: Bool, to answer: inout Answer) throws {
        let axis = tool.values.along
        var points: [AnalysisPoint] = [], used: [AnalysisValues.Sweep] = []
        func leave(_ sweep: AnalysisValues.Sweep, _ harmonic: Int?, _ reason: String) {
            answer.leftOut.append(.init(sampleUID: sample.uid, datasetID: sweep.datasetID, device: sweep.device, temperatureK: sweep.temperatureK, harmonic: harmonic, reason: reason))
        }
        for sweeps in group {
            guard let first = AnalysisValues.first(sweeps) else { continue }
            if let wanted = temperatureK, abs(first.temperatureK - wanted) > ThreeOmegaSampleComparison.Settings().temperatureToleranceK { continue }
            if let missing = harmonics.first(where: { AnalysisValues.value($0, method, in: sweeps) == nil }) {
                leave(first, missing, "no value by \(method): \(AnalysisValues.absence(missing, method, in: sweeps))")
                continue
            }
            guard axis != .angle || first.deviceAngleDeg != nil else {
                leave(first, harmonics.count == 1 ? harmonics[0] : nil, "the device name \"\(first.device)\" gives no angle")
                continue
            }
            points += harmonics.compactMap { harmonic in
                AnalysisValues.value(harmonic, method, in: sweeps).map {
                    .init(quantity: AnalysisValues.quantity, harmonic: harmonic, method: method, value: $0, angleDeg: first.deviceAngleDeg, temperatureK: first.temperatureK,
                          currentRmsA: abs(first.currentRmsA), frequencyHz: first.frequencyHz, device: first.device, source: first.datasetID)
                }
            }
            used.append(sweeps.first { $0.harmonic == harmonics.last } ?? first)
        }
        guard let first = used.min(by: { $0.temperatureK < $1.temperatureK }) else { return }
        guard axis.places(of: points) >= tool.values.atLeast else {
            for sweep in used { leave(sweep, harmonics.count == 1 ? harmonics[0] : nil, "fewer than \(tool.values.atLeast) \(axis.rawValue)s were measured with everything else the same") }
            return
        }
        let result = try store.keep(tool.run(.init(points: points))), report = result.report
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
        answer.results.append(.init(
            id: result.id, sampleUID: sample.uid, sample: sample.name, harmonics: harmonics, method: method,
            temperatureK: axis == .temperature ? nil : mean(used.map(\.temperatureK)), device: axis == .angle ? nil : first.device,
            currentRmsA: mean(used.map { abs($0.currentRmsA) }), frequencyHz: first.frequencyHz, state: report.state, score: report.score,
            summary: whole ? report.summary : Array(report.summary.prefix(1)),
            doubts: harmonics == [1] ? [] : used.flatMap { sweep in sweep.warnings.map { "\(sweep.device), \(sweep.datasetID): \($0)" } }
        ))
    }

    private func notes(_ answer: Answer) -> [String] {
        var notes: [String] = []
        if answer.results.count > 1 { notes.append("一共看了 \(answer.results.count) 组。看得多了，个别一组碰巧像有规律并不奇怪；别的条件也给出同样的答案才可靠") }
        if answer.samples.count > 1 { notes.append("这里每组只给出答案那一行，完整结果用 tool \(tool.name) --result <编号>") }
        if answer.results.isEmpty { notes.append("没有一组能分析，原因在 leftOut") }
        return notes
    }
}
