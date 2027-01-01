import Foundation
import SpinLabCore

extension InboxAgentCommandLine {
    static let screenUsage = "--inbox-agent analyze screen --where '<question>' [--sample <uid,…>] | --run <id>, each with [--library <folder>] [--out <file>]"

    /// `analyze screen` (#1113, `ScreeningRun`): which Samples meet a question, with the numbers, and the run saved under its id
    /// (`ScreeningStore`). `--run` asks a saved run again and says what changed. Exit code: 0 done or the same, 1 a measurement
    /// could not be read or the answer changed, 3 nothing to screen.
    static func analyzeScreen(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let words = try StrictArguments.parse(
            arguments, after: commandIndex(arguments) + 1, values: ["--where", "--sample", "--run", "--library", "--out"], usage: screenUsage
        )
        guard (words["--where"] == nil) != (words["--run"] == nil), words["--run"] == nil || words["--sample"] == nil else {
            throw AppError.validation("analyze screen needs --where or --run. Conditions: \(ScreeningConditions.usage()). Usage: \(screenUsage)")
        }
        let (libraryRoot, output) = try libraryAndOutput(of: "analyze", words: words, environment: environment)
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: libraryRoot) else {
            throw AppError.validation("analyze reads a SpinLab V2 Library only")
        }
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let store = environment.screeningFolder.map { ScreeningStore(folder: $0) } ?? ScreeningStore()
        let old = try words["--run"].map(store.load)
        let samples = (words["--sample"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let fresh = try ScreeningRun.run(
            question: old?.question ?? words["--where"] ?? "", sampleUIDs: old?.askedSamples ?? samples, rootURL: libraryRoot, service: service
        )
        let report = try store.save(fresh, rootURL: libraryRoot, service: service)
        let page = store.runFolder(report.id).appending(path: "index.html")
        let data: Data
        let exitCode: Int32
        if let old {
            let answer = ScreeningRepeat(old: old, new: report, page: page)
            data = try ScreeningRun.encode(answer)
            exitCode = answer.state == "same" ? 0 : 1
        } else {
            data = try ScreeningRun.encode(ScreeningSummary(report, page: page))
            exitCode = report.state == "done" ? 0 : report.state == "partial" ? 1 : 3
        }
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }
}
