import AnalysisSymmetry
import Foundation
import SpinLabCore

/// `--inbox-agent tool …`: the analysis tools beside the screening engine. Each is a calculation of its own with a fixed input
/// and output; this command reads the words, runs the tool and keeps its result under the result's id.
/// Without a tool name it lists the tools; `tool <name> --help` prints the tool's own help.
enum AnalysisToolCommand {
    static let usage = "--inbox-agent tool symmetry --sample <name, uid or batch,…> | --topic <id>, each with [--harmonic 1,2,3] [--method HFE|WA] [--temperature <K>] [--library <folder>]; or tool symmetry --points '<angle>:<value>[±<error>], …' [--error <e>] [--half-turn same|opposite] | --in <points.json> | --result <id>; each with [--out <file>]; or tool symmetry --help"

    private static let libraryWords = ["--harmonic", "--method", "--temperature", "--library"]

    /// Exit code: 0 the answer was calculated (also "cannot judge"), 1 a kept result comes out differently today, 3 the Sample has
    /// nothing to analyse.
    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["symmetry"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "tool needs an action" : "Unknown tool action \(action)") + ". Tools: symmetry (\(SymmetryTool.question)) Usage: \(usage)")
        }
        let words = try StrictArguments.parse(
            arguments, after: index, values: Set(["--points", "--in", "--error", "--half-turn", "--result", "--sample", "--topic", "--out"] + libraryWords), flags: ["--help"], usage: usage
        )
        if words.has("--help") { return ("\(samplesHelp)\n\n\(SymmetryTool.help)", 0) }
        let fromLibrary = words["--sample"] != nil || words["--topic"] != nil
        guard ["--points", "--in", "--result", "--sample", "--topic"].filter({ words[$0] != nil }).count == 1 else {
            throw AppError.validation("tool symmetry needs one of --sample, --topic, --points, --in and --result. Usage: \(usage)")
        }
        guard words["--points"] != nil || (words["--error"] == nil && words["--half-turn"] == nil) else {
            throw AppError.validation("--error and --half-turn go with --points: a file says `halfTurn` itself, and for a Sample SpinLab knows it. Usage: \(usage)")
        }
        guard fromLibrary || !libraryWords.contains(where: { words[$0] != nil }) else {
            throw AppError.validation("\(libraryWords.joined(separator: ", ")) go with --sample or --topic. Usage: \(usage)")
        }
        let store = environment.toolResultsFolder.map { AnalysisToolResults(folder: $0) } ?? AnalysisToolResults()
        if fromLibrary { return try samples(words, store: store, environment: environment) }
        let output = try InboxAgentCommandLine.outputFile(words, outside: nil, environment: environment)

        let report: SymmetryReport
        var exitCode: Int32 = 0
        if let id = words["--result"] {
            let kept: SymmetryReport = try store.load(id)
            report = try SymmetryTool.run(kept.input)
            exitCode = report == kept ? 0 : 1
        } else {
            report = try SymmetryTool.run(input(words))
        }
        try store.keep(report)
        return try written(AnalysisToolResults.encode(report), exitCode, to: output)
    }

    private static let samplesHelp = """
    For a Sample in the Library use --sample: SpinLab takes R_AHE of every harmonic itself (HFE, or --method WA), makes one result for each
    temperature, current, frequency and harmonic, sets --half-turn, names the device of every value and lists in `leftOut` what did not go in
    and why. Copy no numbers. --topic does it for every Sample of a research topic. The rest of this help is about the tool itself.
    """

    private static func samples(_ words: StrictArguments, store: AnalysisToolResults, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let (root, output) = try InboxAgentCommandLine.libraryAndOutput(of: "tool symmetry", words: words, environment: environment)
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: root) else { throw AppError.validation("tool symmetry reads a SpinLab V2 Library only") }
        let assets = LibraryAssetService(libraryStore: LibraryStore())
        func list(_ name: String) -> [String] { (words[name] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        var question = SymmetryOfSamples(store: store, rootURL: root, assets: assets)
        if let method = words["--method"] {
            guard SymmetryValues.Kind.methods.contains(method) else { throw AppError.validation("--method is \(SymmetryValues.Kind.methods.joined(separator: " or "))") }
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
        var samples: [SymmetryOfSamples.Sample]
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
        return try written(ScreeningRun.encode(answer), answer.results.isEmpty ? 3 : 0, to: output)
    }

    private static func written(_ data: Data, _ exitCode: Int32, to output: URL?) throws -> (output: String?, exitCode: Int32) {
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }

    private static func input(_ words: StrictArguments) throws -> SymmetryInput {
        if let path = words["--in"] {
            return try JSONDecoder().decode(SymmetryInput.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        }
        let error = try words["--error"].map { word -> Double in
            guard let value = Double(word) else { throw AppError.validation("--error takes a number, not \(word)") }
            return value
        }
        let halfTurn = try words["--half-turn"].map { word -> SymmetryInput.HalfTurn in
            guard let rule = SymmetryInput.HalfTurn(rawValue: word) else { throw AppError.validation("--half-turn is same or opposite, not \(word). tool symmetry --help says which") }
            return rule
        }
        return try SymmetryInput.parse(words["--points"] ?? "", commonError: error, halfTurn: halfTurn)
    }
}
