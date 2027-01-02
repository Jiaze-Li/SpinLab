import Foundation
import SpinLabCore

extension InboxAgentCommandLine {
    static let topicsUsage = "--inbox-agent topics plan | list | show --topic <id> [--update <id>] | draft --topic <id> | save --draft <draft.json> [--figures <folder>] | submit --draft <draft.json> [--approve <label>] [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] [--views raw,processed,fit] [--with rahe-hc] [--offset none|gap] | submit --approve <label> --topic <id> | submit --tool-result <id,…> --topic <id> | screen --topic <id> --task <label> [--where '<conditions>' --reason <why not the rule>] | publish --topic <id> [--verify-only <update-id>] | publish-scope show | clear | confirm-isolated | set --remote <git remote> --branch <name> --site <https address> --audience <text> --topics all|<id,id>, each with [--library <folder>] (needed by save, submit, screen, publish and publish-scope set | clear | confirm-isolated) [--out <file>]"

    /// `topics list | show | save` (#666): Research Topics and their immutable updates in a V2 Library. `list` and `show`
    /// only read. `save` takes the Library's write lease, validates the draft against the Library, and writes nothing
    /// when anything is wrong or the lease is held elsewhere. Exit code: 0 saved, listed or already stored; 3 refused
    /// or read-only; 2 for a bad command or an unreadable Library record.
    static func topics(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let index = commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        if action == "screen-approve" { throw AppError.validation("topics screen-approve is part of topics submit now: give --approve <label> with the draft of the analysis, or with --topic <id> alone, so that both are published at once") }
        guard ["plan", "list", "show", "draft", "save", "submit", "screen", "publish", "publish-scope"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "topics needs an action" : "Unknown topics action \(action)") + ". Usage: \(topicsUsage)")
        }
        if action == "publish-scope" { return try publishScope(arguments: arguments, index: index + 1, environment: environment) }
        if action == "submit" { return try ResearchSubmitCommand.run(arguments: arguments, index: index, environment: environment) }
        if action == "draft" { return try ResearchDraftCommand.run(arguments: arguments, index: index, environment: environment) }
        if action == "screen" { return try ResearchScreenCommand.run(arguments: arguments, index: index, environment: environment) }
        let own: Set<String> = ["list": [], "show": ["--topic", "--update"], "save": ["--draft", "--figures"], "publish": ["--topic", "--verify-only"]][action] ?? []
        let words = try StrictArguments.parse(arguments, after: index, values: own.union(["--library", "--out"]), usage: topicsUsage)
        if action == "show" || action == "publish", words["--topic"] == nil { throw AppError.validation("topics \(action) needs --topic <id>. Usage: \(topicsUsage)") }
        if action == "save", words["--draft"] == nil { throw AppError.validation("topics save needs --draft <draft.json>. Usage: \(topicsUsage)") }

        let (libraryRoot, output) = try libraryAndOutput(of: "topics \(action)", words: words, writes: ["save", "publish"].contains(action), environment: environment)
        let figures = try words["--figures"].map { path -> URL in
            let url = URL(fileURLWithPath: path, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw AppError.validation("--figures is not a folder")
            }
            if InboxAgentArchivePlanner.isInside(url, of: libraryRoot) || InboxAgentArchivePlanner.isInside(libraryRoot, of: url) {
                throw AppError.validation("--figures and the Library may not contain each other")
            }
            return url
        }

        let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: environment.lease)
        if let reason = service.layoutRefusal() { throw AppError.validation(reason) }
        let encoder = ResearchTopicStore.makeEncoder()
        let data: Data
        var exitCode: Int32 = 0
        switch action {
        case "plan":
            data = try encoder.encode(ResearchPlanAnswer(library: libraryRoot.path, plan: try ResearchPlanStore(rootURL: libraryRoot).read()))
        case "list":
            var list = try service.list()
            list.library = libraryRoot.path
            data = try encoder.encode(list)
        case "show":
            let id = words["--topic"] ?? ""
            guard var shown = try service.show(topicID: id) else { throw AppError.validation("Topic \(id) does not exist in this Library") }
            shown.library = libraryRoot.path
            // The topic stays readable when the plan is not; the reason stands in place of its tasks.
            do {
                let plan = try ResearchPlanStore(rootURL: libraryRoot).read().markdown
                shown.screeningTasks = ResearchScreenCommand.tasks(of: shown, plan: plan, topics: try service.list().topics)
            } catch { shown.screeningTasksUnread = error.localizedDescription }
            // The whole topic with every figure and coverage row is for a file; what is read is one page of it.
            if let output { try encoder.encode(shown).write(to: output, options: .atomic) }
            if let updateID = words["--update"] {
                guard let update = shown.updates.first(where: { $0.id == updateID }) else { throw AppError.validation("Topic \(id) has no update \(updateID)") }
                return (String(decoding: try encoder.encode(ResearchUpdateBrief(update)), as: UTF8.self), 0)
            }
            return (String(decoding: try encoder.encode(ResearchTopicBrief(shown)), as: UTF8.self), 0)
        case "publish":
            let result = try ResearchTopicSyncCoordinator.publishTopic(
                topicID: words["--topic"] ?? "",
                service: service,
                scopeStore: scopeStore(environment),
                syncStore: syncStore(environment),
                publisher: topicPublisher(library: libraryRoot, service: service, environment: environment),
                verifyOnly: words["--verify-only"]
            )
            exitCode = result.exitCode
            data = try encoder.encode(result)
        default:
            let draft = try readDraft(words["--draft"] ?? "")
            let result = try saveResearch(draft: draft, figures: figures, libraryRoot: libraryRoot, service: service, environment: environment)
            exitCode = ["saved", "alreadyStored"].contains(result.state) ? 0 : 3
            data = try encoder.encode(result)
        }
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }

    static func readDraft(_ path: String) throws -> ResearchDraft {
        let draft: ResearchDraft
        do { draft = try JSONDecoder().decode(ResearchDraft.self, from: Data(contentsOf: URL(fileURLWithPath: path))) } catch {
            throw AppError.validation("--draft cannot be read as a \(ResearchContract.draftSchema) file: \(unreadable(error))")
        }
        guard draft.screening == nil else { throw AppError.validation("A draft cannot hold a screening result. Only topics submit --approve publishes one, and only the result SpinLab showed last") }
        if draft.onlyAddsResults { throw AppError.validation("This draft has tool results and no claim. To add them without a judgement leave the draft out: topics submit --topic <id> --tool-result <id,…>") }
        return draft
    }

    /// Which field of a draft stopped the reading, as `claims[1].state`; the system's own message names none.
    private static func unreadable(_ error: Error) -> String {
        func path(_ keys: [any CodingKey]) -> String {
            keys.reduce("") { $0 + ($1.intValue.map { "[\($0)]" } ?? ($0.isEmpty ? "" : ".") + $1.stringValue) }
        }
        switch error {
        case let DecodingError.keyNotFound(key, context): return "\(path(context.codingPath + [key])) is missing"
        case let DecodingError.valueNotFound(_, context), let DecodingError.typeMismatch(_, context): return "\(path(context.codingPath)): \(context.debugDescription)"
        case let DecodingError.dataCorrupted(context):
            return context.codingPath.isEmpty ? context.debugDescription : "\(path(context.codingPath)): \(context.debugDescription)"
        default: return error.localizedDescription
        }
    }

    /// The one save path of `topics save` and `topics submit`. If this process acquires the writable lease it saves
    /// directly; if another SpinLab holds it, it hands the prepared draft and figures to that app and waits for its answer.
    static func saveResearch(
        draft: ResearchDraft, figures: URL?, screening: ResearchScreeningSave? = nil, libraryRoot: URL, service: ResearchTopicService, environment: Environment
    ) throws -> ResearchSaveResult {
        let leaseState = LibraryOpenGuard.acquire(environment.lease, rootURL: libraryRoot)
        defer { environment.lease.release() }
        if leaseState == .writable {
            let keepLocal = (draft.localOnly == true) || ResearchTopicSyncCoordinator.authorizationIssue(
                topicID: draft.topic.id ?? "",
                libraryRoot: libraryRoot,
                scopeStore: scopeStore(environment),
                webRepo: webRepoURL(environment),
                isolation: environment.isolation
            ) != nil
            var result = try service.save(draft: draft, figuresFolder: figures, screening: screening, keepLocal: keepLocal, filling: ThreeOmegaResearchEvidence.Filling(toolResultsFolder: environment.toolResultsFolder))
            try environment.afterSaveBeforeSyncHook?()
            ResearchSyncDecision.recordAfterSave(
                into: &result,
                draft: draft,
                service: service,
                scopeStore: scopeStore(environment),
                syncStore: syncStore(environment),
                webRepo: webRepoURL(environment),
                isolation: environment.isolation,
                backgroundActive: BackgroundPhoneIntake.isRecentlyActive(isolation: environment.isolation)
            )
            return result
        }
        if let blockReason = LibraryOpenGuard.blockReason(rootURL: libraryRoot) {
            return ResearchSaveResult(state: "readOnly", topicID: draft.topic.id, problems: ["\(blockReason). Nothing was written."])
        }
        let requestsDir = environment.topicSaveRequestsDirectory
            ?? ResearchTopicSaveQueue.defaultRequestsDirectory(isolation: environment.isolation)
        var result = try ResearchTopicSaveQueue.submitAndWait(
            draft: draft, figuresFolder: figures, screening: screening, libraryRoot: libraryRoot, requestsDirectory: requestsDir,
            timeout: environment.topicSaveWaitTimeout, processingLimit: environment.topicSaveProcessingLimit
        )
        ResearchSyncDecision.applyAppRecordedDecision(
            into: &result,
            syncStore: syncStore(environment),
            knownPaths: [libraryRoot.path, webRepoURL(environment)?.path, scopeStore(environment).workDirectory.path]
        )
        return result
    }

    /// Takes away the result of an earlier run at `--out` before the work starts: a run that is stopped then leaves none,
    /// and the old success cannot be read as its own.
    static func removeEarlierResult(at output: URL?) throws {
        guard let output else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: output.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return }
        try FileManager.default.removeItem(at: output)
    }
}
