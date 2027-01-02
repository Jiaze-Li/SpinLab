import AnalysisFramework
import AnalysisList
import Foundation
import SpinLabCore

/// `--inbox-agent tool …`: the analyses beside the screening engine. This command knows none of them by name: it reads the words, runs the
/// one that was named on a Sample or on a table, and keeps the results under their ids. Without a name it lists them.
enum AnalysisToolCommand {
    static let usage = "--inbox-agent tool list; or tool <name> --sample <name, uid or batch,…> | --topic <id>, each with [--by <parameter>] [--harmonic 1,2,3] [--method HFE|WA] [--temperature <K>] [--library <folder>]; or tool <name> --in <table.csv> | --result <id>; each with [--out <file>]; or tool <name> --help"

    /// The results of a table somebody handed in.
    private struct Given: Encodable {
        var results: [AnalysisToolResult]
        var refused: [AnalysisOutcome.Refused]
        var unusedColumns: [String]
    }

    private static let libraryWords = ["--by", "--harmonic", "--method", "--temperature", "--library"]

    private static let help = """
    For a Sample in the Library use --sample: SpinLab writes the table itself (HFE, or --method WA), and lists in `leftOut` what is in no result and why.
    Copy no numbers. --topic does it for every Sample of a research topic. Analyses that compare Samples take --by <parameter> (e.g. frontEnergy,
    oxygenPressure, or temperature). --in takes a table of values that are not in the Library; such a result cannot be published as SpinLab's.
    """

    /// Exit code: 0 the answer was calculated (also "cannot judge"), 1 a kept result comes out differently today, 3 nothing could be analysed.
    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let list = analyses.map { "\($0.name) (\($0.title)): \($0.answers)\n  \($0.example)" }.joined(separator: "\n")
        let name = arguments.indices.contains(index) ? arguments[index] : "list"
        if name == "list", arguments.count <= index + 1 { return ("\(list)\nWhich samples show something is not an analysis but the screening engine: analyze screen.\nUsage: \(usage)", 0) }
        guard let analysis = analyses.first(where: { $0.name == name }) else { throw AppError.validation("There is no analysis \(name). Usage: \(usage)\n\(list)") }
        let words = try StrictArguments.parse(
            arguments, after: index, values: Set(["--in", "--result", "--sample", "--topic", "--out"] + libraryWords), flags: ["--help"], usage: usage
        )
        if words.has("--help") { return ("\(analysis.manual)\n\n\(help)\n\(AnalysisTable.specification)", 0) }
        let fromLibrary = words["--sample"] != nil || words["--topic"] != nil
        guard ["--in", "--result", "--sample", "--topic"].filter({ words[$0] != nil }).count == 1 else {
            throw AppError.validation("tool \(name) needs one of --sample, --topic, --in and --result. Usage: \(usage)")
        }
        guard fromLibrary || !libraryWords.contains(where: { words[$0] != nil }) else {
            throw AppError.validation("\(libraryWords.joined(separator: ", ")) go with --sample or --topic. Usage: \(usage)")
        }
        let store = environment.toolResultsFolder.map { AnalysisToolResults(folder: $0) } ?? AnalysisToolResults()
        do {
            if fromLibrary { return try samples(analysis, words, store: store, environment: environment) }
            let output = try InboxAgentCommandLine.outputFile(words, outside: nil, environment: environment)
            let kept = try words["--result"].map(store.load)
            if let kept, kept.report.tool != name { throw AppError.validation("\(kept.id) is a result of \(kept.report.tool), not of \(name)") }
            let table = try kept?.report.table ?? AnalysisTable(csv: String(contentsOf: URL(fileURLWithPath: words["--in"] ?? ""), encoding: .utf8))
            let outcome = try analysis.run(table)
            let results = outcome.reports.map { AnalysisToolResult($0, sampleUID: kept?.sampleUID, sampleUIDs: kept?.sampleUIDs, method: kept?.method, parameter: kept?.parameter) }
            try store.keep(results)
            let given = Given(results: results, refused: outcome.refused, unusedColumns: outcome.unusedColumns)
            return try written(given, kept.map { [$0] != results } == true ? 1 : results.isEmpty ? 3 : 0, to: output)
        } catch let refusal as AnalysisRefusal {
            throw AppError.validation(refusal.description)
        }
    }

    private static func samples(_ analysis: Analysis, _ words: StrictArguments, store: AnalysisToolResults, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let (root, output) = try InboxAgentCommandLine.libraryAndOutput(of: "tool \(analysis.name)", words: words, environment: environment)
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: root) else { throw AppError.validation("tool \(analysis.name) reads a SpinLab V2 Library only") }
        let assets = LibraryAssetService(libraryStore: LibraryStore())
        func list(_ name: String) -> [String] { (words[name] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        var question = AnalysisOfSamples(analysis: analysis, rootURL: root, assets: assets)
        if words["--by"] != nil && !AnalysisLibraryTable.takesParameter(analysis) {
            throw AppError.validation("--by goes with analyses that compare across a parameter; \(analysis.name) does not take --by")
        }
        if AnalysisLibraryTable.takesParameter(analysis) {
            guard let by = words["--by"], !by.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AppError.validation("tool \(analysis.name) with --sample or --topic needs --by <parameter> (e.g. frontEnergy, oxygenPressure, or temperature)")
            }
            question.parameter = by
        }
        if let method = words["--method"] {
            guard AnalysisLibraryTable.methods.contains(method) else { throw AppError.validation("--method is \(AnalysisLibraryTable.methods.joined(separator: " or "))") }
            question.method = method
        }
        question.harmonics = try list("--harmonic").map { text in
            guard let harmonic = Int(text), (1...3).contains(harmonic) else { throw AppError.validation("--harmonic takes 1, 2 and 3, separated by commas") }
            return harmonic
        }
        question.temperatureK = try words["--temperature"].map { text in
            guard let value = Double(text), value.isFinite else { throw AppError.validation("--temperature takes a number in K, for example 70") }
            return value
        }
        // A choice among conditions gives the same results, only fewer; a choice among the values of one result would change it.
        for (word, column) in [("--harmonic", "harmonic"), ("--temperature", "temperature")] where words[word] != nil && !analysis.columns.contains(where: { $0.name == column && $0.need == .each }) {
            throw AppError.validation("\(word): \(analysis.name) puts every \(column) into one result, so it takes all of them")
        }
        if let by = question.parameter, AnalysisLibraryTable.resolveParameter(by)?.canonical == "temperature", words["--temperature"] != nil {
            throw AppError.validation("--temperature cannot be used together with --by temperature")
        }
        var samples: [AnalysisOfSamples.Sample]
        if let topicID = words["--topic"] {
            guard let topic = try ResearchTopicService(rootURL: root, assets: assets, lease: environment.lease).show(topicID: topicID) else {
                throw AppError.validation("Topic \(topicID) does not exist in this Library")
            }
            let uids = Set(topic.updates.flatMap(\.samples).map(\.uid)).sorted()
            samples = uids.compactMap { uid in assets.activeSample(uid, rootURL: root).map { .init(uid: uid, name: $0.displayName) } }
            guard !samples.isEmpty else { throw AppError.validation("Topic \(topicID) names no Sample") }
        } else {
            samples = try list("--sample").flatMap { try question.samples(named: $0) }
            guard !samples.isEmpty else { throw AppError.validation("--sample names no Sample. Usage: \(usage)") }
        }
        var seen = Set<String>()
        samples = samples.filter { seen.insert($0.uid).inserted }
        try InboxAgentCommandLine.removeEarlierResult(at: output)
        let progress = AgentProgress([.init(key: "calculate", text: "正在读取和计算")], write: environment.progress)
        progress.begin("calculate")
        let (answer, kept) = try question.run(samples, counting: progress.count)
        try store.keep(kept)
        _ = progress.finish()
        return try written(answer, answer.results.isEmpty ? 3 : 0, to: output)
    }

    private static func written(_ answer: some Encodable, _ exitCode: Int32, to output: URL?) throws -> (output: String?, exitCode: Int32) {
        let data = try ScreeningRun.encode(answer)
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }
}
