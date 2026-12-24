import Foundation
import SpinLabCore

extension InboxAgentCommandLine {
    static let recomputeUsage = "--inbox-agent analyze recompute --topic <id> [--update <id>] [--library <folder>] [--out <file>]"

    /// `analyze recompute` (#681, `ThreeOmegaResearchRecompute`): recomputes the numbers of a saved research update (the
    /// latest one of the topic unless `--update` names another) from the Datasets it recorded, with today's code, and
    /// reports every number that changed and every Dataset revised or gone since. Read-only: no lease, nothing written but
    /// `--out`. Exit code: 0 unchanged, 1 changed, mismatched (a unit or condition was recorded wrong) or partial (something could
    /// not be compared), 2 for a bad command.
    static func analyzeRecompute(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let index = commandIndex(arguments) + 1
        let words = try InboxAgentArguments.parse(arguments, after: index, values: ["--topic", "--update", "--library", "--out"], usage: recomputeUsage)
        guard let topicID = words["--topic"], !topicID.isEmpty else {
            throw AppError.validation("analyze recompute needs --topic <id>. Usage: \(recomputeUsage)")
        }
        _ = environment.configureRules()
        let path = words["--library"] ?? environment.settingsStore.load().rootPath
        guard let path, !path.isEmpty else { throw AppError.validation("analyze needs a Library: give --library or choose one in SpinLab") }
        let libraryRoot = URL(fileURLWithPath: path, isDirectory: true)
        if let isolation = environment.isolation, !isolation.authorizesLibraryRoot(libraryRoot) {
            throw AppError.validation("Isolated test mode: --library must be the isolated Library")
        }
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: libraryRoot) else {
            throw AppError.validation("analyze reads a SpinLab V2 Library only")
        }
        let output = words["--out"].map { URL(fileURLWithPath: $0, isDirectory: false) }
        if let output {
            if InboxAgentArchivePlanner.isInside(output, of: libraryRoot) { throw AppError.validation("--out may not point into the Library") }
            if let isolation = environment.isolation, !isolation.authorizes(output) {
                throw AppError.validation("Isolated test mode: --out must be inside the isolated folders")
            }
        }
        guard FileManager.default.fileExists(atPath: ResearchTopicStore(rootURL: libraryRoot).topicURL(topicID).path) else {
            throw AppError.validation("Topic \(topicID) does not exist in this Library")
        }
        let report = try ThreeOmegaResearchRecompute.run(
            topicID: topicID, updateID: words["--update"], rootURL: libraryRoot, service: LibraryAssetService(libraryStore: LibraryStore())
        )
        let data = try ResearchTopicStore.makeEncoder().encode(report)
        let exitCode: Int32 = report.state == "unchanged" ? 0 : 1
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }
}
