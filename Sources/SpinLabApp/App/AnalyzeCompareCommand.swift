import Foundation
import SpinLabCore

/// `--inbox-agent analyze compare`: compares aligned samples or conditions across a controlled growth or measurement variable.
enum AnalyzeCompareCommand {
    static let usage = "--inbox-agent analyze compare --sample <name, uid or batch,…> | --topic <id> --by <variable> [--harmonic 1,2,3] [--method HFE|WA] [--quantity R_AHE|Hc] [--temperature <K>] [--device <name>] [--figures <folder>] [--library <folder>] [--out <file>]; or analyze compare --in <compare.json> [--out <file>]; or analyze compare --result <cmp-id> [--out <file>]; or analyze compare --help"

    private static let libraryWords = ["--by", "--harmonic", "--method", "--quantity", "--temperature", "--device", "--figures", "--library"]

    /// Exit code: 0 results produced (or `--help`), 1 kept result changed on recomputation, 3 nothing comparable.
    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let words = try StrictArguments.parse(
            arguments,
            after: index,
            values: Set(["--sample", "--topic", "--in", "--result", "--out"] + libraryWords),
            flags: ["--help"],
            usage: usage
        )
        if words.has("--help") {
            return (CompareTool.help, 0)
        }
        let modes = ["--sample", "--topic", "--in", "--result"].filter { words[$0] != nil }
        guard modes.count == 1 else {
            throw AppError.validation("analyze compare needs one of --sample, --topic, --in, or --result. Usage: \(usage)")
        }
        let fromLibrary = words["--sample"] != nil || words["--topic"] != nil
        if !fromLibrary, let stray = libraryWords.first(where: { words[$0] != nil }) {
            throw AppError.validation("\(stray) goes with --sample or --topic. Usage: \(usage)")
        }

        let store = environment.toolResultsFolder.map { AnalysisToolResults(folder: $0) } ?? AnalysisToolResults()
        if fromLibrary {
            return try runLibrary(words, store: store, environment: environment)
        }
        let output = try InboxAgentCommandLine.outputFile(words, outside: nil, environment: environment)
        let report: CompareReport
        var exitCode: Int32 = 0
        if let id = words["--result"] {
            let kept: CompareReport = try store.load(id)
            report = try CompareTool.run(kept.input)
            exitCode = report == kept ? 0 : 1
        } else {
            guard let path = words["--in"] else {
                throw AppError.validation("analyze compare needs --in <compare.json>. Usage: \(usage)")
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let input = try JSONDecoder().decode(CompareInput.self, from: data)
            report = try CompareTool.run(input)
        }
        try store.keep(report)
        return try written(AnalysisToolResults.encode(report), exitCode, to: output)
    }

    private static func runLibrary(
        _ words: StrictArguments,
        store: AnalysisToolResults,
        environment: InboxAgentCommandLine.Environment
    ) throws -> (output: String?, exitCode: Int32) {
        guard let variable = words["--by"], !variable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppError.validation("analyze compare with --sample or --topic needs --by <variable>. Usage: \(usage)")
        }
        let (root, output) = try InboxAgentCommandLine.libraryAndOutput(of: "analyze compare", words: words, environment: environment)
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: root) else {
            throw AppError.validation("analyze compare reads a SpinLab V2 Library only")
        }
        let figuresFolder = try words["--figures"].map { path -> URL in
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if InboxAgentArchivePlanner.isInside(url, of: root) {
                throw AppError.validation("--figures may not point into the Library")
            }
            if let isolation = environment.isolation, !isolation.authorizes(url) {
                throw AppError.validation("Isolated test mode: --figures must be inside the isolated folders")
            }
            return url
        }

        let assets = LibraryAssetService(libraryStore: LibraryStore())
        func list(_ name: String) -> [String] {
            (words[name] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }

        var runner = CompareOfSamples(store: store, rootURL: root, assets: assets, variable: variable)
        if let quantity = words["--quantity"] {
            guard ["R_AHE", "Hc"].contains(quantity) else {
                throw AppError.validation("--quantity is R_AHE or Hc")
            }
            runner.quantity = quantity
        }
        if let method = words["--method"] {
            guard SymmetryValues.Kind.methods.contains(method) else {
                throw AppError.validation("--method is \(SymmetryValues.Kind.methods.joined(separator: " or "))")
            }
            runner.method = method
        }
        runner.harmonics = try list("--harmonic").map { text in
            guard let h = Int(text), (1...3).contains(h) else {
                throw AppError.validation("--harmonic takes 1, 2, or 3 separated by commas")
            }
            return h
        }
        runner.temperatureK = try words["--temperature"].map { text in
            guard let val = Double(text), val.isFinite else {
                throw AppError.validation("--temperature takes a finite number in K")
            }
            return val
        }
        runner.deviceFilter = words["--device"]
        runner.figuresFolder = figuresFolder

        var samples: [CompareOfSamples.Sample]
        if let topicID = words["--topic"] {
            guard let topic = try ResearchTopicService(rootURL: root, assets: assets, lease: environment.lease).show(topicID: topicID) else {
                throw AppError.validation("Topic \(topicID) does not exist in this Library")
            }
            let uids = Set(topic.updates.flatMap(\.samples).map(\.uid)).sorted()
            samples = uids.compactMap { uid in assets.activeSample(uid, rootURL: root).map { .init(uid: uid, name: $0.displayName) } }
            guard !samples.isEmpty else {
                throw AppError.validation("Topic \(topicID) names no Sample")
            }
        } else {
            samples = try list("--sample").flatMap { try runner.samples(named: $0) }
            guard !samples.isEmpty else {
                throw AppError.validation("--sample names no Sample. Usage: \(usage)")
            }
        }
        var seen = Set<String>()
        samples = samples.filter { seen.insert($0.uid).inserted }

        try InboxAgentCommandLine.removeEarlierResult(at: output)
        let progress = AgentProgress([.init(key: "compare", text: "正在读取和对比")], write: environment.progress)
        progress.begin("compare")
        let answer = try runner.run(samples, counting: progress.count)
        _ = progress.finish()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try written(encoder.encode(answer), answer.results.isEmpty ? 3 : 0, to: output)
    }

    private static func written(_ data: Data, _ exitCode: Int32, to output: URL?) throws -> (output: String?, exitCode: Int32) {
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }
}
