import AnalysisFramework
import Foundation
import SpinLabCore

/// `tool <name> --sample | --topic`: an analysis of what SpinLab has measured, without anybody copying a number. It hands the values of each
/// Sample to the analysis as a table (`AnalysisLibraryTable`), keeps the results under their ids and lists every value that is in none,
/// with the reason. Read-only for the Library.
struct AnalysisOfSamples {
    struct Answer: Codable, Equatable, Sendable {
        var schema = "spinlab.analysis-samples/v1"
        var tool: String
        var library: String
        var samples: [Sample]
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
        var quantity: String
        var method: String
        var conditions: [String]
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

    let analysis: Analysis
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

    /// The answer, and each result as it is kept. A result holds the rows of its own series and no others, and `harmonics` and `temperatureK`
    /// only leave out whole series. So its id is the same with and without them, and publishing, which asks without them, finds it again.
    func run(_ samples: [Sample], counting: ((Int, Int) -> Void)? = nil) throws -> (answer: Answer, kept: [AnalysisToolResult]) {
        for (name, given) in [("harmonic", !harmonics.isEmpty), ("temperature", temperatureK != nil)] where given && !analysis.columns.contains(where: { $0.name == name && $0.need == .each }) {
            throw AppError.validation("--\(name) goes with analyses that give each \(name) a result of its own. \(analysis.name) reads all of them at once, and leaving some out by hand would change its answer")
        }
        // Nothing is extracted from a sweep that goes in as it was read.
        let method = AnalysisLibraryTable.readsSweeps(analysis) ? "as read" : method
        let report = try ThreeOmegaReadOnlyAnalysis.run(selection: .init(sampleUIDs: samples.map(\.uid)), rootURL: rootURL, service: assets, counting: counting)
        var answer = Answer(tool: analysis.name, library: rootURL.path, samples: samples, results: [], leftOut: [], notes: [])
        for input in report.inputs where !input.reasons.isEmpty {
            answer.leftOut.append(.init(sampleUID: input.sampleUID ?? "", datasetID: input.datasetID, fileName: input.fileName, device: input.device, reason: input.reasons.joined(separator: " | ")))
        }
        var kept: [AnalysisToolResult] = []
        for sample in samples {
            func leave(_ row: AnalysisLibraryTable.Row, _ reason: String) {
                answer.leftOut.append(.init(sampleUID: sample.uid, datasetID: row.sweep.datasetID, device: row.sweep.device, temperatureK: row.sweep.temperatureK, harmonic: row.harmonic, reason: reason))
            }
            let limit = ThreeOmegaSampleComparison.Settings().temperatureToleranceK
            let rows = AnalysisLibraryTable.rows(report.sweeps.filter { $0.sampleUID == sample.uid }, method: method).filter { row in
                (harmonics.isEmpty || harmonics.contains(row.harmonic)) && temperatureK.map { abs($0 - row.temperatureK) <= limit } != false
            }
            let needsAngle = analysis.columns.contains { $0.name == "angle" && $0.need == .required }
            let usable = try rows.flatMap { row -> [AnalysisLibraryTable.Row] in
                if AnalysisLibraryTable.readsSweeps(analysis) {
                    let readings = try AnalysisLibraryTable.readings(row, rootURL: rootURL, assets: assets)
                    if readings.isEmpty { leave(row, "the Dataset records no \(row.harmonic)ω signal") }
                    return readings
                }
                if row.value == nil { leave(row, "no value by \(method): \(row.absence)") } else if needsAngle, row.sweep.deviceAngleDeg == nil { leave(row, "the device name \"\(row.sweep.device)\" gives no angle") } else { return [row] }
                return []
            }
            guard !usable.isEmpty else { continue }
            let outcome = try analysis.run(AnalysisLibraryTable.table(usable, for: analysis))
            for refused in outcome.refused {
                                // A Dataset gives one row for each harmonic, so the two name a row. Every table has both columns (`AnalysisLibraryTable.table`).
                let refusedRows = Set(zip(refused.table.rows(of: AnalysisTable.source), refused.table.rows(of: "harmonic")).map { "\($0) \($1)" })
                for row in rows where refusedRows.contains("\(row.sweep.datasetID) \(Double(row.harmonic))") {
                    leave(row, refused.reason + (refused.conditions.isEmpty ? "" : " (\(refused.conditions.joined(separator: ", ")))"))
                }
            }
            for report in outcome.reports {
                let result = try AnalysisToolResult(report, sampleUID: sample.uid, method: method), sources = Set(report.table.rows(of: AnalysisTable.source))
                let doubts = Set(usable.filter { $0.harmonic > 1 && sources.contains($0.sweep.datasetID) }.flatMap { row in row.sweep.warnings.map { "\(row.sweep.device), \(row.sweep.datasetID): \($0)" } })
                kept.append(result)
                answer.results.append(.init(
                    id: result.id, sampleUID: sample.uid, sample: sample.name, quantity: AnalysisLibraryTable.quantity(for: analysis), method: method, conditions: report.conditions, state: report.state, score: report.score,
                    summary: samples.count == 1 ? report.summary : Array(report.summary.prefix(1)), doubts: doubts.sorted()
                ))
            }
        }
        answer.notes = notes(answer)
        return (answer, kept)
    }

    private func notes(_ answer: Answer) -> [String] {
        var notes: [String] = []
        if answer.results.count > 1 { notes.append("一共看了 \(answer.results.count) 组。看得多了，个别一组碰巧像有规律并不奇怪；别的条件也给出同样的答案才可靠") }
        if answer.samples.count > 1 { notes.append("这里每组只给出答案那一行，完整结果用 tool \(analysis.name) --result <编号>") }
        if answer.results.isEmpty { notes.append("没有一组能分析，原因在 leftOut") }
        return notes
    }
}
