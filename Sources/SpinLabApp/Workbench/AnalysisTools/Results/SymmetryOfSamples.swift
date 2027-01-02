import AnalysisSymmetry
import Foundation
import SpinLabCore

/// `tool symmetry --sample | --topic`: the symmetry of what SpinLab has measured, without anybody copying a number. It reads R_AHE
/// as `analyze run` does, puts the Datasets of one Sample, temperature, current, frequency and harmonic together, asks the tool
/// about each group and lists every value that did not go in, with the reason. Read-only for the Library.
struct SymmetryOfSamples {
    struct Answer: Codable, Equatable, Sendable {
        var schema = "spinlab.symmetry-samples/v1"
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
        var quantity = "R_AHE"
        var harmonic: Int
        var method: String
        var temperatureK: Double
        var currentRmsA: Double
        var frequencyHz: Double?
        /// What half a turn does to this harmonic; SpinLab sets it.
        var halfTurn: String
        var state: String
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

    var store = AnalysisToolResults()
    let rootURL: URL
    let assets: LibraryAssetService
    var method = "HFE"
    /// Empty: every harmonic that was measured.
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
        var answer = Answer(library: rootURL.path, samples: samples, method: method, results: [], leftOut: [], notes: [])
        for input in report.inputs where !input.reasons.isEmpty {
            answer.leftOut.append(.init(sampleUID: input.sampleUID ?? "", datasetID: input.datasetID, fileName: input.fileName, device: input.device, reason: input.reasons.joined(separator: " | ")))
        }
        for sample in samples {
            let datasets = Dictionary(grouping: report.sweeps.filter { $0.sampleUID == sample.uid }, by: \.datasetID).sorted { $0.key < $1.key }.map(\.value)
            for group in SymmetryValues.conditions(datasets) {
                let measured = Set(group.joined().map(\.harmonic)).union([1]).sorted()
                for harmonic in harmonics.isEmpty ? measured : harmonics {
                    try add(.init(harmonic: harmonic, method: method), of: group, sample: sample, whole: samples.count == 1, to: &answer)
                }
            }
        }
        answer.results.sort { ($0.sample, $0.harmonic, $0.temperatureK, $0.currentRmsA) < ($1.sample, $1.harmonic, $1.temperatureK, $1.currentRmsA) }
        answer.notes = notes(answer)
        return answer
    }

    private func add(_ kind: SymmetryValues.Kind, of group: [[SymmetryValues.Sweep]], sample: Sample, whole: Bool, to answer: inout Answer) throws {
        var points: [SymmetryInput.Point] = [], used: [SymmetryValues.Sweep] = []
        func leave(_ sweep: SymmetryValues.Sweep, _ reason: String) {
            answer.leftOut.append(.init(sampleUID: sample.uid, datasetID: sweep.datasetID, device: sweep.device, temperatureK: sweep.temperatureK, harmonic: kind.harmonic, reason: reason))
        }
        for sweeps in group {
            guard let sweep = sweeps.first(where: { $0.harmonic == kind.harmonic }) ?? sweeps.min(by: { $0.harmonic < $1.harmonic }) else { continue }
            if let wanted = temperatureK, abs(sweep.temperatureK - wanted) > ThreeOmegaSampleComparison.Settings().temperatureToleranceK { continue }
            guard let value = kind.value(in: sweeps) else {
                leave(sweep, "no value by \(kind.method): \(kind.absence(in: sweeps))")
                continue
            }
            guard let angle = sweep.deviceAngleDeg else {
                leave(sweep, "the device name \"\(sweep.device)\" gives no angle")
                continue
            }
            points.append(.init(angleDeg: angle, value: value, source: sweep.datasetID, device: sweep.device))
            used.append(sweep)
        }
        guard let first = used.min(by: { $0.temperatureK < $1.temperatureK }) else { return }
        let directions = Set(points.map { $0.key % 180_000 }).count
        guard directions > 1 else {
            for sweep in used { leave(sweep, "the only direction measured under this condition") }
            return
        }
        let report = try SymmetryTool.run(.init(points: points, halfTurn: kind.halfTurn))
        try store.keep(report)
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
        answer.results.append(.init(
            id: report.id, sampleUID: sample.uid, sample: sample.name, harmonic: kind.harmonic, method: kind.method, temperatureK: mean(used.map(\.temperatureK)),
            currentRmsA: mean(used.map { abs($0.currentRmsA) }), frequencyHz: first.frequencyHz, halfTurn: kind.halfTurn.rawValue, state: report.state.rawValue,
            summary: whole ? report.summary : Array(report.summary.prefix(1)),
            doubts: kind.harmonic == 1 ? [] : used.flatMap { sweep in sweep.warnings.map { "\(sweep.device), \(sweep.datasetID): \($0)" } }
        ))
    }

    private func notes(_ answer: Answer) -> [String] {
        var notes = ["角度规则由 SpinLab 按谐波阶数定：1ω、3ω 转 180° 数值相同，2ω 变号。器件是 Hall bar，霍尔引线跟着电流一起转"]
        if answer.results.count > 1 { notes.append("一共看了 \(answer.results.count) 组。看得多了，个别一组碰巧像有对称性并不奇怪；相邻温度也给出同样的答案才可靠") }
        if answer.samples.count > 1 { notes.append("这里每组只给出答案那一行，完整结果用 tool symmetry --result <编号>") }
        if answer.results.isEmpty { notes.append("没有一组能分析，原因在 leftOut") }
        return notes
    }
}
