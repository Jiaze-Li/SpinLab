import Foundation
import SpinLabCore

/// #666: R_AHE by HFE, R_AHE by WA and Hc for the 3ω Datasets of an explicit selection, as one table file and a short summary.
/// It draws nothing and saves nothing to the Library (read-only, no lease). The Datasets are read and the loops processed
/// exactly as `analyze figures` does, and every number comes from the three tools of `ThreeOmegaLoopExtraction`; a chosen subset
/// is a filter of the table, never another calculation, and HFE never stands in for WA or the reverse. Reached as
/// `--inbox-agent analyze extract`.
enum ThreeOmegaExtractionTable {
    typealias Figures = ThreeOmegaStandardFigureSet

    /// The words of `--only`.
    enum Method: String, CaseIterable, Sendable {
        case hfe, wa, hc

        var label: String {
            switch self {
            case .hfe: "HFE"
            case .wa: "WA"
            case .hc: "Hc"
            }
        }

        /// R_AHE is in ohm, Hc in tesla.
        var unit: String { self == .hc ? "T" : "Ω" }
    }

    static let schemaName = "spinlab.three-omega.extractions/v1"
    static let header = ["sample", "device", "temperature_K", "harmonic", "method", "value", "unit", "dataset", "reason"]

    /// One line of the table: a value, or the reason there is none.
    struct Row: Sendable, Equatable {
        var sample: String
        var device: String
        var temperatureK: Double?
        var harmonic: Int
        var method: Method
        var value: Double?
        var datasetID: String
        var reason: String?
    }

    /// The methods asked for, in the order hfe, wa, hc; all three when nothing is said.
    static func parseMethods(_ text: String?) throws -> [Method] {
        guard let text else { return Method.allCases }
        let words = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let asked = try words.map { word -> Method in
            guard let method = Method(rawValue: word) else { throw AppError.validation("Unknown method \(word); --only takes hfe, wa, hc, separated by commas") }
            return method
        }
        guard !asked.isEmpty else { throw AppError.validation("--only needs at least one of hfe, wa, hc") }
        return Method.allCases.filter(asked.contains)
    }

    /// The table of a read selection. Rows are ordered by Sample, device, temperature, harmonic, method.
    static func rows(_ loaded: ThreeOmegaStandardFigureRun.Loaded, methods: [Method]) -> [Row] {
        let names = Dictionary(loaded.samples.map { ($0.uid, $0.name) }, uniquingKeysWith: { first, _ in first })
        var rows: [Row] = []
        for read in loaded.reads {
            for harmonic in Figures.standardHarmonics {
                let sample = names[read.sampleUID] ?? read.sampleUID
                switch read.outcome(harmonic) {
                case let .sweep(sweep):
                    guard let extraction = sweep.extraction else { continue }
                    for method in methods {
                        let (value, tool): (Double?, ThreeOmegaLoopExtraction.Outcome) = switch method {
                        case .hfe: (extraction.raheHFEOhm, extraction.outcomes.hfe)
                        case .wa: (extraction.raheWAOhm, extraction.outcomes.wa)
                        case .hc: (extraction.hcT, extraction.outcomes.hc)
                        }
                        rows.append(Row(
                            sample: sample, device: sweep.device, temperatureK: sweep.temperatureK, harmonic: harmonic, method: method,
                            value: value, datasetID: sweep.datasetID, reason: value == nil ? (tool.reason ?? "the value is not finite") : nil
                        ))
                    }
                case let .ambiguous(why), let .readFailure(why):
                    for method in methods {
                        rows.append(Row(
                            sample: sample, device: read.device ?? "", temperatureK: read.temperatureK, harmonic: harmonic, method: method,
                            value: nil, datasetID: read.datasetID, reason: why
                        ))
                    }
                case .missingHarmonic:
                    continue
                }
            }
        }
        return rows.sorted {
            ($0.sample, $0.device, $0.temperatureK ?? -1, $0.harmonic, Method.allCases.firstIndex(of: $0.method) ?? 0, $0.datasetID)
                < ($1.sample, $1.device, $1.temperatureK ?? -1, $1.harmonic, Method.allCases.firstIndex(of: $1.method) ?? 0, $1.datasetID)
        }
    }

    static func csv(_ rows: [Row]) -> String {
        func cell(_ text: String) -> String {
            text.contains(where: { ",\"\n".contains($0) }) ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
        }
        var lines = [header.joined(separator: ",")]
        for row in rows {
            lines.append([
                row.sample, row.device, row.temperatureK.map { String(format: "%g", $0) } ?? "", "\(row.harmonic)", row.method.label,
                row.value.map { String(format: "%.12g", $0) } ?? "", row.method.unit, row.datasetID, row.reason ?? "",
            ].map(cell).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// What the command prints: where the table is, the counts, and the reasons grouped with counts; never a row.
    struct Summary: Codable, Sendable {
        struct Absent: Codable, Sendable {
            var method: String
            var reason: String
            var count: Int
        }

        struct Count: Codable, Sendable {
            var values = 0
            var absent = 0
        }

        var schema = ThreeOmegaExtractionTable.schemaName
        var state: String
        var table: String
        var methods: [String]
        var rows: Int
        var byMethod: [String: Count]
        var absent: [Absent]
        var moreAbsentGroups: Int
        var inputs: ThreeOmegaStandardFigureContract.Inputs
        var unusedInputs: [ThreeOmegaStandardFigureRun.UnusedGroup]
        var moreUnusedGroups: Int
    }

    static func run(
        selection: ThreeOmegaReadOnlyAnalysis.Selection, methods: [Method], rootURL: URL, service: LibraryAssetService, outputFile: URL
    ) throws -> Summary {
        guard !FileManager.default.fileExists(atPath: outputFile.path) else {
            throw AppError.validation("--out must be a new file: a table of an earlier run would be overwritten")
        }
        let loaded = try ThreeOmegaStandardFigureRun.load(selection: selection, rootURL: rootURL, service: service, extractions: true)
        let rows = rows(loaded, methods: methods)
        try FileManager.default.createDirectory(at: outputFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(csv(rows).utf8).write(to: outputFile, options: .atomic)

        var byMethod: [String: Summary.Count] = [:]
        var groups: [String: Summary.Absent] = [:]
        for row in rows {
            if row.value != nil {
                byMethod[row.method.label, default: .init()].values += 1
            } else {
                byMethod[row.method.label, default: .init()].absent += 1
                let reason = String((row.reason ?? "").prefix(240))
                groups[row.method.label + "\u{1f}" + reason, default: .init(method: row.method.label, reason: reason, count: 0)].count += 1
            }
        }
        let ordered = groups.values.sorted { ($1.count, $0.method, $0.reason) < ($0.count, $1.method, $1.reason) }
        var inputs = loaded.inputs
        let unused = ThreeOmegaStandardFigureRun.unusedGroups(inputs.items)
        inputs.items = []
        let state: String
        if !rows.contains(where: { $0.value != nil }) { state = "nothingToTabulate" }
        else if loaded.inputs.failed > 0 { state = "partial" }
        else { state = "done" }
        return Summary(
            state: state, table: outputFile.path, methods: methods.map(\.label), rows: rows.count, byMethod: byMethod,
            absent: Array(ordered.prefix(ThreeOmegaStandardFigureRun.summaryGroupLimit)),
            moreAbsentGroups: max(0, ordered.count - ThreeOmegaStandardFigureRun.summaryGroupLimit), inputs: inputs,
            unusedInputs: unused.shown, moreUnusedGroups: unused.more
        )
    }

    static func exitCode(_ summary: Summary) -> Int32 { summary.state == "done" ? 0 : summary.state == "partial" ? 1 : 3 }

    static func encode(_ summary: Summary) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(summary), as: UTF8.self)
    }
}
