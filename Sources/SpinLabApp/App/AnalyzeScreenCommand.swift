import Foundation
import SpinLabCore
import SpinLabScreening

/// `analyze screen` (#1113, `ScreeningRun`): which Samples meet a question, with the numbers, and the run saved under its id
/// (`ScreeningStore`). It prints one page (`ScreeningDigest`); the whole list goes to `--out`. `--run` asks a saved run again and
/// says what changed; with `--detail` it shows every number of the named Samples in that run and calculates nothing.
enum AnalyzeScreenCommand {
    static let usage = "--inbox-agent analyze screen --where '<question>' [--sample <uid,…>] | --run <id> [--detail <sample,…> [--temperature <K>]], each with [--library <folder>] [--out <file>]"

    static let steps = [AgentProgress.Step(key: "calculate", text: "正在读取和计算"), .init(key: "figures", text: "正在画符合样品的图")]

    /// Exit code: 0 done or the same, 1 a measurement could not be read or the answer changed, 3 nothing to screen.
    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let words = try StrictArguments.parse(
            arguments, after: InboxAgentCommandLine.commandIndex(arguments) + 1,
            values: ["--where", "--sample", "--run", "--detail", "--temperature", "--library", "--out"], usage: usage
        )
        guard (words["--where"] == nil) != (words["--run"] == nil), words["--run"] == nil || words["--sample"] == nil else {
            throw AppError.validation("analyze screen needs --where or --run. Conditions: \(ScreeningEngine.conditions). Usage: \(usage)")
        }
        guard words["--detail"] == nil || words["--run"] != nil, words["--temperature"] == nil || words["--detail"] != nil else {
            throw AppError.validation("--detail goes with --run, and --temperature with --detail. Usage: \(usage)")
        }
        let (libraryRoot, output) = try InboxAgentCommandLine.libraryAndOutput(of: "analyze", words: words, environment: environment)
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: libraryRoot) else {
            throw AppError.validation("analyze reads a SpinLab V2 Library only")
        }
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let store = environment.screeningFolder.map { ScreeningStore(folder: $0) } ?? ScreeningStore()
        let old = try words["--run"].map(store.load)
        func written(_ data: Data, _ exitCode: Int32) throws -> (output: String?, exitCode: Int32) {
            guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
            try data.write(to: output, options: .atomic)
            return (nil, exitCode)
        }
        if let old, let names = words["--detail"] {
            return try written(ScreeningRun.encode(detail(of: old, names: names, temperature: words["--temperature"], store: store)), 0)
        }
        let samples = (words["--sample"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // Minutes of work follow: when they end in an error, the answer of an earlier run may not stand there as this one.
        try InboxAgentCommandLine.removeEarlierResult(at: output)
        let progress = AgentProgress(steps, write: environment.progress)
        progress.begin("calculate")
        let fresh = try ScreeningRun.run(
            question: old?.question ?? words["--where"] ?? "", sampleUIDs: old?.askedSamples ?? samples, rootURL: libraryRoot, service: service,
            counting: progress.count
        )
        progress.begin("figures")
        let report = try store.save(fresh, draw: { try ScreeningRun.draw(&$0, into: $1, rootURL: libraryRoot, service: service, counting: progress.count) })
        let page = store.runFolder(report.id).appending(path: "index.html")
        if let old {
            let answer = ScreeningRepeat(old: old, new: report, page: page)
            return try written(ScreeningRun.encode(answer), answer.state == "same" ? 0 : 1)
        }
        if let output { try ScreeningRun.encode(ScreeningSummary(report, page: page)).write(to: output, options: .atomic) }
        let digest = ScreeningDigest(report, page: page, more: "analyze screen --run \(report.id) --detail <sample,…> [--temperature <K>]")
        return (String(decoding: try ScreeningRun.encode(digest), as: UTF8.self), report.state == "done" ? 0 : report.state == "partial" ? 1 : 3)
    }

    /// The numbers of the Samples named in `names` (separated by commas) as the run has them.
    static func detail(of report: ScreeningReport, names: String, temperature: String?, store: ScreeningStore) throws -> ScreeningDetail {
        let kelvin = try temperature.map { text -> Double in
            guard let value = Double(text), value.isFinite else { throw AppError.validation("--temperature takes a number in K, for example 70") }
            return value
        }
        let asked = names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return try ScreeningDetail(report, folder: store.runFolder(report.id), names: asked, temperatureK: kelvin)
    }
}
