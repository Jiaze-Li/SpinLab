import Analyses
import AnalysisCommon
import Foundation
import SpinLabCore

/// `--inbox-agent tool …`: the analyses beside the screening engine. This command knows none of them by name: it reads the words, runs the
/// one that was named on the Library or on a table, and keeps its results under their ids. Without a name it lists them.
enum AnalysisToolCommand {
    static let usage = "--inbox-agent tool list; or tool <name> --sample <name, uid or batch,…> | --topic <id>, each with [--harmonic 1,2,3] [--method HFE|WA] [--temperature <K>] [--library <folder>]; or tool <name> --in <table.csv> [--<option of the tool> <value>] | --result <id>; each with [--out <file>]; or tool <name> --help"

    private static let libraryWords = ["--harmonic", "--method", "--temperature", "--library"]

    private static let help = """
    For a Sample in the Library use --sample: SpinLab takes the values itself (HFE, or --method WA), makes one result for everything that was measured
    alike, and lists in `leftOut` what did not go in and why. Copy no numbers. --topic does it for every Sample of a research topic.
    --in is for values that are not in the Library, and such a result cannot be published as SpinLab's.
    """

    /// Exit code: 0 the answer was calculated (also "cannot judge"), 1 a kept result comes out differently today, 3 the Sample has
    /// nothing to analyse.
    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let name = arguments.indices.contains(index) ? arguments[index] : "list"
        if name == "list", arguments.count <= index + 1 { return ("\(Analyses.list)\n\nWhich samples show something is not an analysis but the screening engine: analyze screen.\nUsage: \(usage)", 0) }
        guard let tool = Analyses.all.first(where: { $0.name == name }) else { throw AppError.validation("There is no analysis \(name). Usage: \(usage)\n\(Analyses.list)") }
        let options = tool.options.keys.map { "--\($0)" }
        let words = try StrictArguments.parse(
            arguments, after: index, values: Set(["--in", "--result", "--sample", "--topic", "--out"] + libraryWords + options), flags: ["--help"], usage: usage
        )
        if words.has("--help") { return ("\(tool.manual)\n\n\(help)\n\(AnalysisTool.tableHelp)", 0) }
        let fromLibrary = words["--sample"] != nil || words["--topic"] != nil
        guard ["--in", "--result", "--sample", "--topic"].filter({ words[$0] != nil }).count == 1 else {
            throw AppError.validation("tool \(name) needs one of --sample, --topic, --in and --result. Usage: \(usage)")
        }
        guard words["--in"] != nil || !options.contains(where: { words[$0] != nil }) else {
            throw AppError.validation("\(options.joined(separator: ", ")) go with --in: for a Sample SpinLab knows it. Usage: \(usage)")
        }
        guard fromLibrary || !libraryWords.contains(where: { words[$0] != nil }) else {
            throw AppError.validation("\(libraryWords.joined(separator: ", ")) go with --sample or --topic. Usage: \(usage)")
        }
        let store = environment.toolResultsFolder.map { AnalysisToolResults(folder: $0) } ?? AnalysisToolResults()
        if fromLibrary { return try samples(tool, words, store: store, environment: environment) }
        let output = try InboxAgentCommandLine.outputFile(words, outside: nil, environment: environment)
        if let id = words["--result"] {
            let kept = try store.load(id)
            guard kept.report.tool == name else { throw AppError.validation("\(id) is a result of \(kept.report.tool), not of \(name)") }
            let result = try store.keep(tool.run(kept.report.input))
            return try written([result], result == kept ? 0 : 1, to: output)
        }
        let given = tool.options.keys.compactMap { option in words["--\(option)"].map { (option, $0) } }
        let table = try String(contentsOf: URL(fileURLWithPath: words["--in"] ?? ""), encoding: .utf8)
        return try written(tool.run(table: table, options: Dictionary(uniqueKeysWithValues: given)).map(store.keep), 0, to: output)
    }

    private static func samples(_ tool: AnalysisTool, _ words: StrictArguments, store: AnalysisToolResults, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let (root, output) = try InboxAgentCommandLine.libraryAndOutput(of: "tool \(tool.name)", words: words, environment: environment)
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: root) else { throw AppError.validation("tool \(tool.name) reads a SpinLab V2 Library only") }
        let assets = LibraryAssetService(libraryStore: LibraryStore())
        func list(_ name: String) -> [String] { (words[name] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        var question = AnalysisOfSamples(tool: tool, store: store, rootURL: root, assets: assets)
        if let method = words["--method"] {
            guard AnalysisValues.methods.contains(method) else { throw AppError.validation("--method is \(AnalysisValues.methods.joined(separator: " or "))") }
            question.method = method
        }
        question.harmonics = try list("--harmonic").map { text in
            guard !tool.values.together, let harmonic = Int(text), tool.values.harmonics.contains(harmonic) else {
                throw AppError.validation("--harmonic \(text): tool \(tool.name) takes \(tool.takes)\(tool.values.together ? ", always together" : "")")
            }
            return harmonic
        }
        question.temperatureK = try words["--temperature"].map { text in
            guard tool.values.along != .temperature else { throw AppError.validation("tool \(tool.name) follows the temperature, so it needs every temperature") }
            guard let value = Double(text), value.isFinite else { throw AppError.validation("--temperature takes a number in K, for example 70") }
            return value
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
        let answer = try question.run(samples, counting: progress.count)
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
