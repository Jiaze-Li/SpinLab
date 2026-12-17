import Foundation
import SpinLabCore

/// Headless entry for the local Agent (#528), the same binary as the app. No window or app state exists
/// in this mode. Phase 1 offers two read-only commands:
///
///     SpinLab --inbox-agent preview --input <folder> [--library <folder>] [--archive-root <folder>]
///             [--answers <answers.json>] [--out <preview.json>]
///     SpinLab --inbox-agent samples [--library <folder>] [--query <text>] [--out <samples.json>]
///
/// Without `--library` the Library the app uses is read. Output goes to stdout unless `--out` is given,
/// and `--out` may not point into the input folder, the archive or the Library.
enum InboxAgentCommandLine {
    static let flag = "--inbox-agent"

    /// nil when the launch is not an Agent command, otherwise the process exit code.
    static func runIfRequested(arguments: [String]) -> Int32? {
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        let command = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
        do {
            let output = try execute(command: command, arguments: arguments)
            if let output { print(output) }
            return 0
        } catch {
            // failure-handled: reported on stderr with a non-zero exit code
            fputs("SpinLab inbox-agent error: \(error.localizedDescription)\n", stderr)
            return 2
        }
    }

    struct Environment {
        var configureRules: () -> String = LibraryMigrationRunner.configureRulesLikeTheApp
        var isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active
        var settingsStore = LibrarySettingsStore()
        var makeService: () -> InboxAgentPreviewService = InboxAgentCommandLine.serviceLikeTheApp
    }

    /// Returns the JSON to print, or nil when it was written to `--out`.
    static func execute(command: String, arguments: [String], environment: Environment = Environment()) throws -> String? {
        func value(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        func folder(_ name: String) throws -> URL? {
            guard let path = value(name) else { return nil }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw AppError.validation("\(name) is not a folder")
            }
            return url
        }
        let rulesBook = environment.configureRules()
        let libraryRoot = try folder("--library") ?? environment.settingsStore.load().rootPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let isolation = environment.isolation, let libraryRoot, !isolation.authorizesLibraryRoot(libraryRoot) {
            throw AppError.validation("Isolated test mode: --library must be the isolated Library")
        }
        let output = value("--out").map { URL(fileURLWithPath: $0, isDirectory: false) }
        let service = environment.makeService()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601

        let data: Data
        var protected: [URL] = libraryRoot.map { [$0] } ?? []
        switch command {
        case "preview":
            guard let input = try folder("--input") else { throw AppError.validation("preview needs --input <folder>") }
            let archive = try folder("--archive-root")
            if let libraryRoot, InboxAgentArchivePlanner.isInside(input, of: libraryRoot) || InboxAgentArchivePlanner.isInside(libraryRoot, of: input) {
                throw AppError.validation("--input and the Library may not contain each other")
            }
            var answers: InboxAgentAnswers?
            if let path = value("--answers") {
                answers = try JSONDecoder().decode(InboxAgentAnswers.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                guard answers?.schema == InboxAgentAnswers.schemaName else {
                    throw AppError.validation("--answers is not a \(InboxAgentAnswers.schemaName) file")
                }
            }
            protected += [input] + (archive.map { [$0] } ?? [])
            let preview = service.preview(.init(inputRoot: input, libraryRoot: libraryRoot, archiveRoot: archive, answers: answers, rulesBook: rulesBook))
            data = try encoder.encode(preview)
        case "samples":
            data = try encoder.encode(service.sampleList(libraryRoot: libraryRoot, query: value("--query")))
        default:
            throw AppError.validation("Use --inbox-agent preview or --inbox-agent samples")
        }
        guard let output else { return String(decoding: data, as: UTF8.self) }
        if protected.contains(where: { InboxAgentArchivePlanner.isInside(output, of: $0) }) {
            throw AppError.validation("--out may not point into the input folder, the archive or the Library")
        }
        if let isolation = environment.isolation, !isolation.authorizes(output) {
            throw AppError.validation("Isolated test mode: --out must be inside the isolated folders")
        }
        try data.write(to: output, options: .atomic)
        return nil
    }

    /// The same parts the app builds at launch: the default workflow bundle's import pipeline, the
    /// Registry the Inbox reads and the workflow definitions of the Rules Book configured above.
    static func serviceLikeTheApp() -> InboxAgentPreviewService {
        var registry = XLSXPrefixSampleRegistryIndex.fromEnvironment(previewRowCount: 10)
        if !registry.isLoaded, let url = LibraryArchiveScanService().currentSampleRegistryFileURL() {
            registry = XLSXPrefixSampleRegistryIndex.fromFileURL(url, previewRowCount: 10)
        }
        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        return InboxAgentPreviewService(
            importPipeline: pipeline,
            draftBuilder: InboxConfirmationDraftBuilder(
                metadataExtension: pipeline.metadataExtension,
                sampleRegistry: registry,
                workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
            )
        )
    }
}
