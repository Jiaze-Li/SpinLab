import Foundation
import SpinLabCore

/// Headless entry for the local Agent (#528), the same binary as the app. No window or app state exists
/// in this mode. `preview` and `samples` only read; `apply` runs a confirmed preview:
///
///     SpinLab --inbox-agent preview --input <folder> [--library <folder>] [--archive-root <folder>]
///             [--answers <answers.json>] [--out <preview.json>]
///     SpinLab --inbox-agent apply --plan <preview.json> --input <folder> [--library <folder>]
///             [--archive-root <folder>] [--answers <answers.json>] [--clean-input] [--out <result.json>]
///     SpinLab --inbox-agent samples [--library <folder>] [--query <text>] [--out <samples.json>]
///     SpinLab --inbox-agent archive-folders list | set --prefix <PN> --folder <folder> | remove --prefix <PN>
///     SpinLab --inbox-agent plot --result <result.json> [--library <folder>] [--out <plots.json>]
///     SpinLab --inbox-agent run --input <folder> [--library <folder>] [--archive-root <folder>] [--answers <answers.json>]
///             [--confirm <planDigest>] [--out <run.json>]
///     SpinLab --inbox-agent trial status | reset [--reason <text>]
///     SpinLab --inbox-agent analyze list [--library <folder>] [--out <list.json>]
///     SpinLab --inbox-agent analyze options [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] [--library <folder>]
///             [--out <options.json>]
///     SpinLab --inbox-agent analyze run [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] [--library <folder>]
///             [--out <analysis.json>]
///     SpinLab --inbox-agent analyze figures [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] --out <folder>
///             [--views raw,processed,fit] [--with rahe-hc] [--offset none|gap] [--library <folder>]
///     SpinLab --inbox-agent analyze extract [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] --out <table.csv>
///             [--only hfe,wa,hc] [--library <folder>]
///     SpinLab --inbox-agent analyze recompute --topic <id> [--update <id>] [--library <folder>] [--out <recompute.json>]
///     SpinLab --inbox-agent topics plan | list | show --topic <id> | save --draft <draft.json> [--figures <folder>] | publish --topic <id> | publish-scope show|set|clear
///             [--library <folder>] [--out <file>]
///
/// `apply` takes the same inputs as the preview it confirms and runs only while a fresh preview still
/// has that plan's digest. Its exit code is 0 when everything finished, 1 when something is left to
/// finish (run it again) and 3 when the plan is stale or the run was refused, with nothing written.
/// Without `--library` the Library the app uses is read. Output goes to stdout unless `--out` is given,
/// and `--out` may not point into the input folder, the archive or the Library.
///
/// `plot` draws the 3ω Plots of the measurements a confirmed run stored (`--result` is that run's result)
/// with the 3ω plot settings applied in the Library, and reports each figure. It writes Plots only; its exit
/// code is 0 when every figure has a final result, 1 when one failed (run it again) and 3 when nothing could
/// be drawn (no 3ω plot settings applied, or the Library is open in SpinLab).
///
/// `run` is the one-step run (#601, `InboxAgentRunService`): preview, judge, then stop once or archive, import and move
/// the checked input files to the Trash. Its exit code is 0 when it ran, 1 when part of it is left, 3 when it was stale or
/// refused and 4 when it stopped for a person (needs confirmation, or not ready in auto mode); nothing is written then.
/// `trial` shows or resets the trial record that decides between those modes. `run`, `trial` and `archive-folders` read
/// their words strictly (`InboxAgentArguments`).
///
/// `analyze` is read-only (#646, `ThreeOmegaReadOnlyAnalysis`): `list` names the 3ω Datasets, `options` says from the
/// columns what the selected ones can be analysed for (#644, `DatasetAnalysisOptionsRun`) and `run` analyses the ones selected. It reads words strictly, takes no Library lease and writes only `--out`. Its exit code is 0 when nothing
/// failed, 1 when an input could not be read and 3 when nothing selected could be analysed. `analyze figures`
/// (#666, `ThreeOmegaStandardFigureRun`) draws, for every Sample and temperature, the loops of all its devices together (1ω, 2ω, 3ω;
/// processed by default, `--views` adds raw or fit, `--with rahe-hc` adds R_AHE(T) and Hc(T), `--offset gap` offsets the loops), a
/// contact sheet and the list of what was not drawn into the new folder `--out`; it prints a short summary and has the same exit codes. `analyze recompute`
/// (#681, `ThreeOmegaResearchRecompute`) recomputes a saved research update's numbers from the Datasets it recorded and
/// lists every one that changed; exit code 0 unchanged, 1 changed or not all compared. `analyze extract` (#666,
/// `ThreeOmegaExtractionTable`) computes R_AHE by HFE, R_AHE by WA and Hc, all or the ones `--only` names, for the selected
/// Datasets without drawing: one new table file `--out` and a short summary; same exit codes as `analyze figures`.
///
/// `topics` (#666, `ResearchTopicService`) keeps Research Topics and their immutable updates in a V2 Library: `list` and
/// `show` read, `save` validates a draft against the Library and takes the write lease (refused as `readOnly` while another
/// SpinLab holds it). Words are read strictly; its exit code is 0 when saved, listed or already stored and 3 when refused.
enum InboxAgentCommandLine {
    static let flag = "--inbox-agent"

    /// nil when the launch is not an Agent command, otherwise the process exit code.
    static func runIfRequested(arguments: [String]) -> Int32? {
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        let command = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
        do {
            let outcome = try run(command: command, arguments: arguments)
            if let output = outcome.output { print(output) }
            return outcome.exitCode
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
        var workflowDefinitions: () -> [WorkflowDefinition] = { WorkflowDefinitionStore().loadResult().definitions }
        var lease: LibraryWriteLease = .shared
        var topicSaveRequestsDirectory: URL? = nil
        var topicSaveWaitTimeout: TimeInterval = ResearchTopicSaveQueue.defaultTimeout
        var topicSaveProcessingLimit: TimeInterval = ResearchTopicSaveQueue.defaultProcessingLimit
        /// Where the researcher's publish authorization and the publisher's private clone live (nil: SpinLab's own data folder).
        var researchPublishDirectory: URL? = nil
        var publishRootURL: URL = PublishFeatureStore.defaultPublishRootURL
        var researchPublishVerifySeconds: Double = 60
        var researchPublishVerifyInterval: Double = 3
        var trialStore: InboxAgentTrialStore = .live()
        var trashInputFile: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        var afterSaveBeforeSyncHook: (() throws -> Void)? = nil
    }

    /// Returns the JSON to print (nil when it was written to `--out`) and the exit code.
    static func run(command: String, arguments: [String], environment: Environment = Environment()) throws -> (output: String?, exitCode: Int32) {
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
        if command == "archive-folders" { return try archiveFolders(arguments: arguments, environment: environment) }
        if command == "trial" { return try trial(arguments: arguments, environment: environment) }
        if command == "analyze" { return try analyze(arguments: arguments, environment: environment) }
        if command == "relay" { return try MeasurementRelayCommand.run(arguments: arguments, environment: environment) }
        if command == "raw-plots" { return try RawPlotCommand.run(arguments: arguments, environment: environment) }
        if command == "topics" { return try topics(arguments: arguments, environment: environment) }
        if command == "growths" { return try growths(arguments: arguments, environment: environment) }
        if command == "new-samples" { return try newSamples(arguments: arguments, environment: environment) }
        if command == "run" {
            // Strict before anything is read: every later lookup below then sees the one value given (#608).
            _ = try InboxAgentArguments.parse(
                arguments, after: commandIndex(arguments), values: ["--input", "--library", "--archive-root", "--answers", "--confirm", "--out"],
                usage: runUsage
            )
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
        var exitCode: Int32 = 0
        var protected: [URL] = libraryRoot.map { [$0] } ?? []
        func previewRequest() throws -> InboxAgentPreviewService.Request {
            // A cleaning run removes the input folder it emptied; running that plan again then finds no folder, which
            // reads as an empty one (nothing is written unless the plan's files are verifiably archived and stored).
            let removedInput = command == "apply" && arguments.contains("--clean-input")
                && value("--input").map { !FileManager.default.fileExists(atPath: $0) } == true
            guard let input = removedInput ? value("--input").map({ URL(fileURLWithPath: $0, isDirectory: true) }) : try folder("--input") else {
                throw AppError.validation("\(command) needs --input <folder>")
            }
            let archive = try folder("--archive-root")
            if let libraryRoot, InboxAgentArchivePlanner.isInside(input, of: libraryRoot) || InboxAgentArchivePlanner.isInside(libraryRoot, of: input) {
                throw AppError.validation("--input and the Library may not contain each other")
            }
            if let archive, let libraryRoot, InboxAgentArchivePlanner.isInside(archive, of: libraryRoot) || InboxAgentArchivePlanner.isInside(libraryRoot, of: archive) {
                throw AppError.validation("--archive-root and the Library may not contain each other")
            }
            var answers: InboxAgentAnswers?
            if let path = value("--answers") {
                answers = try Self.answers(at: path)
            }
            // Without --archive-root the Library settings' folder of each batch prefix decides (#599).
            let prefixRoots = archive == nil ? ArchiveRootSettings.urls(environment.settingsStore.load()) : [:]
            protected += [input] + (archive.map { [$0] } ?? Array(prefixRoots.values))
            var request = InboxAgentPreviewService.Request(
                inputRoot: input, libraryRoot: libraryRoot, archiveRoot: archive, prefixArchiveRoots: prefixRoots,
                answers: answers, rulesBook: rulesBook
            )
            if let isolation = environment.isolation { request.archiveRootAllowed = { isolation.authorizes($0) } }
            return request
        }
        func checkOutput() throws {
            guard let output else { return }
            if protected.contains(where: { InboxAgentArchivePlanner.isInside(output, of: $0) }) {
                throw AppError.validation("--out may not point into the input folder, the archive or the Library")
            }
            if let isolation = environment.isolation, !isolation.authorizes(output) {
                throw AppError.validation("Isolated test mode: --out must be inside the isolated folders")
            }
        }
        switch command {
        case "preview":
            data = try encoder.encode(service.preview(try previewRequest()))
        case "apply":
            guard let planPath = value("--plan") else { throw AppError.validation("apply needs --plan <preview.json>, the preview that was confirmed") }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let plan = try decoder.decode(InboxAgentPreview.self, from: Data(contentsOf: URL(fileURLWithPath: planPath)))
            let request = try previewRequest()
            if let isolation = environment.isolation, let archive = request.archiveRoot, !isolation.authorizes(archive) {
                throw AppError.validation("Isolated test mode: --archive-root must be inside the isolated folders")
            }
            try checkOutput()
            let applier = InboxAgentApplyService(previewService: service, workflowDefinitions: environment.workflowDefinitions(), lease: environment.lease)
            let result = applier.apply(.init(preview: request, confirmedPlan: plan, cleanInput: arguments.contains("--clean-input")))
            exitCode = result.state == "done" ? 0 : result.state == "partial" ? 1 : 3
            data = try encoder.encode(result)
        case "run":
            let request = try previewRequest()
            if let isolation = environment.isolation, let archive = request.archiveRoot, !isolation.authorizes(archive) {
                throw AppError.validation("Isolated test mode: --archive-root must be inside the isolated folders")
            }
            try checkOutput()
            var applier = InboxAgentApplyService(previewService: service, workflowDefinitions: environment.workflowDefinitions(), lease: environment.lease)
            applier.trashInputFile = environment.trashInputFile
            let result = try InboxAgentRunService(applier: applier, store: environment.trialStore)
                .run(.init(preview: request, confirm: value("--confirm")))
            exitCode = ["applied": 0, "partial": 1, "needsConfirmation": 4, "stopped": 4][result.state] ?? 3
            FileHandle.standardError.write(Data((result.summary + "\n").utf8))
            data = try encoder.encode(result)
        case "samples":
            data = try encoder.encode(service.sampleList(libraryRoot: libraryRoot, query: value("--query")))
        case "plot":
            guard let resultPath = value("--result") else {
                throw AppError.validation("plot needs --result <result.json>, the result of the confirmed run")
            }
            guard let libraryRoot else { throw AppError.validation("plot needs a Library: give --library or choose one in SpinLab") }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let applied = try decoder.decode(InboxAgentApplyResult.self, from: Data(contentsOf: URL(fileURLWithPath: resultPath)))
            guard applied.schema == InboxAgentApplyResult.schemaName else {
                throw AppError.validation("--result is not a \(InboxAgentApplyResult.schemaName) file")
            }
            try checkOutput()
            let report = plotBatch(Self.storedBatch(applied), libraryRoot: libraryRoot, service: service, lease: environment.lease)
            exitCode = report.state == "done" ? 0 : report.state == "partial" ? 1 : 3
            data = try encoder.encode(report)
        default:
            throw AppError.validation("Use --inbox-agent preview, apply, run, trial, plot, raw-plots, relay, analyze, topics, growths, new-samples, samples or archive-folders")
        }
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try checkOutput()
        do {
            try data.write(to: output, options: .atomic)
        } catch where command == "apply" || command == "run" {
            // The run has already written what it reports: print the result rather than lose it.
            FileHandle.standardError.write(Data("--out could not be written (\(error.localizedDescription)); the result follows on stdout.\n".utf8))
            return (String(decoding: data, as: UTF8.self), max(exitCode, 1))
        }
        return (nil, exitCode)
    }

    /// `archive-folders list | set | remove`: the Library settings' prefix -> archive folder list without the window. Edits go
    /// through `ArchiveRootSettings.save`, the entry the settings screen uses, so both apply the same checks.
    static func archiveFolders(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let index = commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        let usage = "--inbox-agent archive-folders list | set --prefix <PN> --folder <folder> | remove --prefix <PN>"
        let allowed: Set<String> = ["list": [], "set": ["--prefix", "--folder"], "remove": ["--prefix"]][action] ?? []
        guard ["list", "set", "remove"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "archive-folders needs an action" : "Unknown archive-folders action \(action)") + ". Usage: \(usage)")
        }
        let words = try InboxAgentArguments.parse(arguments, after: index, values: allowed, usage: usage)
        func value(_ name: String) -> String? { words[name] }
        let current = environment.settingsStore.load()
        let result: Result<LibrarySettings, ArchiveRootSettings.Refusal>
        switch action {
        case "list":
            result = .success(current)
        case "set":
            guard let prefix = value("--prefix"), let path = value("--folder") else {
                throw AppError.validation("archive-folders set needs --prefix <PN> and --folder <folder>. Usage: \(usage)")
            }
            result = ArchiveRootSettings.save(
                URL(fileURLWithPath: path, isDirectory: true), for: prefix, in: current,
                store: environment.settingsStore, isolation: environment.isolation
            )
        case "remove":
            guard let prefix = value("--prefix") else { throw AppError.validation("archive-folders remove needs --prefix <PN>. Usage: \(usage)") }
            result = ArchiveRootSettings.saveRemoving(prefix, from: current, store: environment.settingsStore)
        default:
            throw AppError.validation("Use --inbox-agent archive-folders list, set or remove")
        }
        let settings: LibrarySettings
        let refusal: String?
        switch result {
        case let .success(updated): (settings, refusal) = (updated, nil)
        case let .failure(error): (settings, refusal) = (current, error.text)
        }
        let report = ArchiveFoldersReport(
            state: refusal == nil ? "ok" : "refused", refusal: refusal,
            folders: ArchiveRootSettings.entries(settings).map {
                .init(prefix: $0.prefix, path: $0.path, exists: FileManager.default.fileExists(atPath: $0.path))
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (String(decoding: try encoder.encode(report), as: UTF8.self), refusal == nil ? 0 : 3)
    }

    /// `analyze list | options | run`: read-only 3ω evidence from stored Datasets. It writes nothing but `--out`, which may not be
    /// inside the Library, and reads no plot setting.
    static func analyze(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let index = commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        if action == "recompute" { return try analyzeRecompute(arguments: arguments, environment: environment) }
        let usage = "--inbox-agent analyze list | options | run [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>], each with [--library <folder>] [--out <file>]; "
            + "or analyze figures [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] --out <folder> [--views raw,processed,fit] [--with rahe-hc] [--offset none|gap] [--library <folder>]; "
            + "or analyze extract [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] --out <table.csv> [--only hfe,wa,hc] [--library <folder>]; "
            + "or analyze recompute --topic <id> [--update <id>] [--library <folder>] [--out <file>]"
        guard ["list", "options", "run", "figures", "extract"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "analyze needs an action" : "Unknown analyze action \(action)") + ". Usage: \(usage)")
        }
        let selecting: Set<String> = action == "list" ? [] : ["--dataset", "--source", "--sample"]
        let words = try InboxAgentArguments.parse(
            arguments, after: index, values: selecting.union(["--library", "--out"]).union(action == "figures" ? ["--views", "--with", "--offset"] : action == "extract" ? ["--only"] : []), usage: usage
        )
        func ids(_ name: String) -> [String] {
            (words[name] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let selection = ThreeOmegaReadOnlyAnalysis.Selection(datasetIDs: ids("--dataset"), sourceIDs: ids("--source"), sampleUIDs: ids("--sample"))
        guard action == "list" || !selection.isEmpty else {
            throw AppError.validation("analyze \(action) needs --dataset, --source or --sample; nothing is chosen for you. Usage: \(usage)")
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
        let service = LibraryAssetService(libraryStore: LibraryStore())
        if action == "extract" {
            guard let output else { throw AppError.validation("analyze extract needs --out <table.csv> for the table. Usage: \(usage)") }
            let summary = try ThreeOmegaExtractionTable.run(
                selection: selection, methods: try ThreeOmegaExtractionTable.parseMethods(words["--only"]), rootURL: libraryRoot,
                service: service, outputFile: output
            )
            return (try ThreeOmegaExtractionTable.encode(summary), ThreeOmegaExtractionTable.exitCode(summary))
        }
        if action == "figures" {
            guard let output else { throw AppError.validation("analyze figures needs --out <folder> for the figures. Usage: \(usage)") }
            let report = try ThreeOmegaStandardFigureRun.run(
                selection: selection,
                request: try ThreeOmegaStandardFigureRun.parseRequest(views: words["--views"], with: words["--with"], offset: words["--offset"]), rootURL: libraryRoot,
                service: service, outputFolder: output
            )
            let summary = try ThreeOmegaStandardFigureRun.encodeSummary(ThreeOmegaStandardFigureRun.summary(report, folder: output))
            return (summary, report.state == "done" ? 0 : report.state == "partial" ? 1 : 3)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data: Data
        var exitCode: Int32 = 0
        if action == "list" {
            data = try encoder.encode(ThreeOmegaReadOnlyAnalysis.list(rootURL: libraryRoot, service: service))
        } else if action == "options" {
            let report = try DatasetAnalysisOptionsRun.run(
                datasetIDs: selection.datasetIDs, sourceIDs: selection.sourceIDs, sampleUIDs: selection.sampleUIDs, rootURL: libraryRoot, service: service
            )
            exitCode = DatasetAnalysisOptionsRun.exitCode(report)
            data = try encoder.encode(report)
        } else {
            let report = try ThreeOmegaReadOnlyAnalysis.run(selection: selection, rootURL: libraryRoot, service: service)
            exitCode = report.state == "done" ? 0 : report.state == "partial" ? 1 : 3
            data = try encoder.encode(report)
        }
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }

    static func answers(at path: String) throws -> InboxAgentAnswers {
        let answers = try JSONDecoder().decode(InboxAgentAnswers.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard answers.schema == InboxAgentAnswers.schemaName else {
            throw AppError.validation("--answers is not a \(InboxAgentAnswers.schemaName) file")
        }
        return answers
    }

    static let runUsage = "--inbox-agent run --input <folder> [--library <folder>] [--archive-root <folder>] [--answers <answers.json>] [--confirm <planDigest>] [--out <run.json>]"

    /// The index of the command word (the one after `--inbox-agent`).
    static func commandIndex(_ arguments: [String]) -> Int { (arguments.firstIndex(of: flag) ?? 0) + 1 }

    /// `trial status | reset`: the trial record of the one-step run without running a batch.
    static func trial(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let index = commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        let usage = "--inbox-agent trial status | reset [--reason <text>]"
        guard ["status", "reset"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "trial needs an action" : "Unknown trial action \(action)") + ". Usage: \(usage)")
        }
        let words = try InboxAgentArguments.parse(arguments, after: index, values: action == "reset" ? ["--reason"] : [], usage: usage)
        var ledger = try environment.trialStore.load()
        if action == "reset" {
            ledger.reset(reason: words["--reason"] ?? "Reset from the command line: a batch was corrected after it ran.", at: Date())
            try environment.trialStore.save(ledger)
        }
        let report = TrialReport(
            mode: ledger.mode, consecutiveMatches: ledger.consecutiveMatches, threshold: InboxAgentTrialLedger.threshold,
            batchesAwaitingConfirmation: ledger.pending.count, recent: Array(ledger.history.suffix(10))
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return (String(decoding: try encoder.encode(report), as: UTF8.self), 0)
    }

    struct TrialReport: Encodable {
        var schema = "spinlab.inbox-agent.trial-status/v1"
        var mode: String
        var consecutiveMatches: Int
        var threshold: Int
        var batchesAwaitingConfirmation: Int
        var recent: [InboxAgentTrialLedger.Event]
    }

    struct ArchiveFoldersReport: Encodable {
        struct Folder: Encodable { var prefix: String; var path: String; var exists: Bool }
        var schema = "spinlab.inbox-agent.archive-folders.v1"
        var state: String
        var refusal: String?
        var folders: [Folder]
    }

    /// Sample UID → the Source IDs a confirmed run stored (or found stored) for it.
    static func storedBatch(_ result: InboxAgentApplyResult) -> [String: Set<String>] {
        var batch: [String: Set<String>] = [:]
        for measurement in result.measurements where ["stored", "alreadyStored"].contains(measurement.library.source) {
            guard let uid = measurement.library.sampleUID, !measurement.library.sourceIDs.isEmpty else { continue }
            batch[uid, default: []].formUnion(measurement.library.sourceIDs)
        }
        return batch
    }

    /// Holds the Library's write lease for the run, then draws on the main actor while the main run loop
    /// turns: the Agent runs from the app's launch, before the app's own run loop has started.
    static func plotBatch(
        _ batch: [String: Set<String>], libraryRoot: URL, service previewService: InboxAgentPreviewService, lease: LibraryWriteLease
    ) -> ThreeOmegaBatchPlotRun.Report {
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: libraryRoot) else {
            return .init(state: "refused", detail: "Only a SpinLab V2 Library can be plotted into.")
        }
        guard Thread.isMainThread else {
            return .init(state: "refused", detail: "Plotting runs on the main thread only.")
        }
        switch LibraryMigrationGuard.acquire(lease, rootURL: libraryRoot) {
        case .writable:
            break
        case let .readOnly(reason):
            lease.release()
            return .init(state: "readOnly", detail: "\(reason). Close SpinLab, or open another Library in it, then run again.")
        default:
            lease.release()
            return .init(state: "readOnly", detail: "The Library could not be opened for writing.")
        }
        defer { lease.release() }
        let service = LibraryAssetService(libraryStore: previewService.libraryStore)
        service.writeLease = lease
        return MainActor.assumeIsolated {
            let box = MainRunLoopResult<ThreeOmegaBatchPlotRun.Report>()
            Task { @MainActor in box.value = await ThreeOmegaBatchPlotRun.run(batch: batch, rootURL: libraryRoot, service: service) }
            while box.value == nil { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
            return box.value!
        }
    }

    /// The same parts the app builds at launch: the default workflow bundle's import pipeline
    /// and the workflow definitions of the Rules Book configured above.
    static func serviceLikeTheApp() -> InboxAgentPreviewService {
        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        return InboxAgentPreviewService(
            importPipeline: pipeline,
            draftBuilder: InboxConfirmationDraftBuilder(
                metadataExtension: pipeline.metadataExtension,
                workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
            )
        )
    }
}

/// A result written by a main-actor task while the main run loop waits for it.
@MainActor
private final class MainRunLoopResult<Value> {
    var value: Value?
}
