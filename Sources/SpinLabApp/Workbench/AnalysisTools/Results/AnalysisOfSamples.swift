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
        var sampleUIDs: [String]?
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
    /// The controlled parameter name (`--by`) for analyses that declare a `parameter` column.
    var parameter: String?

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

    /// The answer, and each result as it is kept. A result holds the rows of its own series and no others, its conditions are made from these
    /// rows or, for one Sample, from that Sample, and `harmonics` and `temperatureK` only leave out whole series. So its id is the same with
    /// and without them and whichever other Samples were chosen, and publishing, which asks for the Samples in it alone, finds it again.
    func run(_ samples: [Sample], counting: ((Int, Int) -> Void)? = nil) throws -> (answer: Answer, kept: [AnalysisToolResult]) {
        let takesParameter = AnalysisLibraryTable.takesParameter(analysis)
        let resolvedParam: (canonical: String, unit: String, tagIDs: [String])?
        if takesParameter {
            guard let parameter, !parameter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AppError.validation("tool \(analysis.name) with --sample or --topic needs --by <parameter> (e.g. frontEnergy, oxygenPressure, or temperature)")
            }
            guard let resolved = AnalysisLibraryTable.resolveParameter(parameter) else {
                throw AppError.validation("Unknown comparison variable '\(parameter)'. Use 'temperature' or a known Growth tag/field (e.g. frontEnergy, oxygenPressure, growthTemperature, laserVoltage).")
            }
            resolvedParam = resolved
        } else {
            resolvedParam = nil
        }
        let isTempParam = resolvedParam?.canonical == "temperature"
        for (name, given) in [("harmonic", !harmonics.isEmpty), ("temperature", temperatureK != nil)] where given && !analysis.columns.contains(where: { $0.name == name && $0.need == .each }) {
            throw AppError.validation("--\(name) goes with analyses that give each \(name) a result of its own. \(analysis.name) reads all of them at once, and leaving some out by hand would change its answer")
        }
        if isTempParam && temperatureK != nil {
            throw AppError.validation("--temperature cannot be used together with --by temperature")
        }
        // Nothing is extracted from a sweep that goes in as it was read.
        let method = AnalysisLibraryTable.readsSweeps(analysis) ? "as read" : method
        let report = try ThreeOmegaReadOnlyAnalysis.run(selection: .init(sampleUIDs: samples.map(\.uid)), rootURL: rootURL, service: assets, counting: counting)
        var answer = Answer(tool: analysis.name, library: rootURL.path, samples: samples, results: [], leftOut: [], notes: [])
        for input in report.inputs where !input.reasons.isEmpty {
            answer.leftOut.append(.init(sampleUID: input.sampleUID ?? "", datasetID: input.datasetID, fileName: input.fileName, device: input.device, reason: input.reasons.joined(separator: " | ")))
        }

        let sampleNames = Dictionary(samples.map { ($0.uid, $0.name) }, uniquingKeysWith: { a, _ in a })
        var substratesByUID: [String: String] = [:]
        var growthByUID: [String: (value: Double?, problem: String?)] = [:]
        if let resolvedParam {
            let catalog = try assets.listMeasurementCatalog(rootURL: rootURL)
            let catalogBySample = Dictionary(grouping: catalog.datasets, by: \.sampleUID)
            for sample in samples {
                substratesByUID[sample.uid] = assets.activeSample(sample.uid, rootURL: rootURL)?.substrateDisplay.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !isTempParam {
                    growthByUID[sample.uid] = AnalysisLibraryTable.growthValue(tagIDs: resolvedParam.tagIDs, entries: catalogBySample[sample.uid] ?? [], variableName: resolvedParam.canonical)
                }
            }
        }

        let needsAngle = analysis.columns.contains { $0.name == "angle" && $0.need == .required }
        let needsSubstrate = analysis.columns.contains { $0.name == "substrate" }
        let limit = ThreeOmegaSampleComparison.Settings().temperatureToleranceK
        var kept: [AnalysisToolResult] = []

        func evaluate(_ rawRows: [AnalysisLibraryTable.Row], pooled: Bool, fallbackSample: Sample?) throws {
            func leave(_ row: AnalysisLibraryTable.Row, _ reason: String) {
                answer.leftOut.append(.init(sampleUID: row.sweep.sampleUID, datasetID: row.sweep.datasetID, device: row.sweep.device, temperatureK: row.sweep.temperatureK, harmonic: row.harmonic, reason: reason))
            }
            let enriched = rawRows.map { raw -> AnalysisLibraryTable.Row in
                var row = raw
                row.sampleName = sampleNames[row.sweep.sampleUID] ?? fallbackSample?.name ?? row.sweep.sampleUID
                row.substrate = substratesByUID[row.sweep.sampleUID] ?? ""
                if let resolvedParam {
                    row.parameterName = resolvedParam.canonical
                    row.parameterValue = isTempParam ? row.temperatureK : growthByUID[row.sweep.sampleUID]?.value
                }
                return row
            }
            /// Why a row cannot be in any result.
            func absence(_ row: AnalysisLibraryTable.Row) -> String? {
                if AnalysisLibraryTable.readsSweeps(analysis) { return nil }
                if row.value == nil { return "no value by \(method): \(row.absence)" }
                if needsAngle, row.sweep.deviceAngleDeg == nil { return "the device name \"\(row.sweep.device)\" gives no angle" }
                if needsSubstrate, row.substrate.isEmpty { return "sample has no recorded substrate" }
                if resolvedParam != nil, !isTempParam, let problem = growthByUID[row.sweep.sampleUID]?.problem { return problem }
                if takesParameter, row.parameterValue == nil { return "missing parameter \(resolvedParam?.canonical ?? "")" }
                return nil
            }
            let alike = pooled ? AnalysisLibraryTable.bySeries(enriched, for: analysis) { absence($0) == nil } : enriched
            let filtered = alike.filter { row in
                (harmonics.isEmpty || harmonics.contains(row.harmonic)) && (isTempParam || temperatureK.map { abs($0 - row.temperatureK) <= limit } != false)
            }
            let usable = try filtered.flatMap { row -> [AnalysisLibraryTable.Row] in
                if AnalysisLibraryTable.readsSweeps(analysis) {
                    let readings = try AnalysisLibraryTable.readings(row, rootURL: rootURL, assets: assets)
                    if readings.isEmpty { leave(row, "the Dataset records no \(row.harmonic)ω signal") }
                    return readings
                }
                guard let reason = absence(row) else { return [row] }
                leave(row, reason)
                return []
            }
            guard !usable.isEmpty else { return }
            let table = try AnalysisLibraryTable.table(usable, for: analysis, parameterUnit: resolvedParam?.unit ?? "1", omitTemperatureCondition: isTempParam)
            let outcome = try analysis.run(table)
            for refused in outcome.refused {
                // A Dataset gives one row for each harmonic, so the two name a row. Every table has both columns (`AnalysisLibraryTable.table`).
                let refusedRows = Set(zip(refused.table.rows(of: AnalysisTable.source), refused.table.rows(of: "harmonic")).map { "\($0) \($1)" })
                for row in filtered where refusedRows.contains("\(row.sweep.datasetID) \(Double(row.harmonic))") {
                    leave(row, refused.reason + (refused.conditions.isEmpty ? "" : " (\(refused.conditions.joined(separator: ", ")))"))
                }
            }
            let uidByDataset = Dictionary(usable.map { ($0.sweep.datasetID, $0.sweep.sampleUID) }, uniquingKeysWith: { a, _ in a })
            for report in outcome.reports {
                let sources = Set(report.table.rows(of: AnalysisTable.source))
                let participatingUIDs: [String]
                if pooled {
                    participatingUIDs = Array(Set(sources.compactMap { uidByDataset[$0] })).sorted()
                } else {
                    participatingUIDs = [fallbackSample?.uid ?? sources.compactMap { uidByDataset[$0] }.first ?? ""]
                }
                let primaryUID = participatingUIDs.first ?? ""
                let result = AnalysisToolResult(
                    report,
                    sampleUID: primaryUID,
                    sampleUIDs: pooled ? participatingUIDs : nil,
                    method: method,
                    parameter: resolvedParam?.canonical
                )
                let doubts = Set(usable.filter { $0.harmonic > 1 && sources.contains($0.sweep.datasetID) }.flatMap { row in row.sweep.warnings.map { "\(row.sweep.device), \(row.sweep.datasetID): \($0)" } })
                kept.append(result)
                let resultSampleName = pooled
                    ? participatingUIDs.compactMap { sampleNames[$0] }.joined(separator: ", ")
                    : (fallbackSample?.name ?? sampleNames[primaryUID] ?? primaryUID)
                answer.results.append(.init(
                    id: result.id, sampleUID: primaryUID, sampleUIDs: pooled ? participatingUIDs : nil, sample: resultSampleName,
                    quantity: AnalysisLibraryTable.quantity(for: analysis), method: method, conditions: report.conditions, state: report.state, score: report.score,
                    summary: samples.count == 1 || pooled ? report.summary : Array(report.summary.prefix(1)), doubts: doubts.sorted()
                ))
            }
        }

        if AnalysisLibraryTable.takesMultipleSamples(analysis) && !isTempParam {
            try evaluate(AnalysisLibraryTable.rows(report.sweeps, method: method), pooled: true, fallbackSample: nil)
        } else {
            for sample in samples {
                try evaluate(AnalysisLibraryTable.rows(report.sweeps.filter { $0.sampleUID == sample.uid }, method: method), pooled: false, fallbackSample: sample)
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
