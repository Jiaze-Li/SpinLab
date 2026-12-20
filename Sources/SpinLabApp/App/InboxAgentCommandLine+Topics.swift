import Foundation
import SpinLabCore

extension InboxAgentCommandLine {
    static let topicsUsage = "--inbox-agent topics list | show --topic <id> | save --draft <draft.json> [--figures <folder>] | submit --draft <draft.json> [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] [--views raw,processed,fit] [--with rahe-hc] [--offset none|gap] | publish --topic <id> | publish-scope show | clear | set --remote <git remote> --branch <name> --site <https address> --audience <text> --topics all|<id,id>, each with [--library <folder>] [--out <file>]"

    /// `topics list | show | save` (#666): Research Topics and their immutable updates in a V2 Library. `list` and `show`
    /// only read. `save` takes the Library's write lease, validates the draft against the Library, and writes nothing
    /// when anything is wrong or the lease is held elsewhere. Exit code: 0 saved, listed or already stored; 3 refused
    /// or read-only; 2 for a bad command or an unreadable Library record.
    static func topics(arguments: [String], environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let index = commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["list", "show", "save", "submit", "publish", "publish-scope"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "topics needs an action" : "Unknown topics action \(action)") + ". Usage: \(topicsUsage)")
        }
        if action == "publish-scope" { return try publishScope(arguments: arguments, index: index + 1, environment: environment) }
        if action == "submit" { return try ResearchSubmitCommand.run(arguments: arguments, index: index, environment: environment) }
        let own: Set<String> = ["list": [], "show": ["--topic"], "save": ["--draft", "--figures"], "publish": ["--topic"]][action] ?? []
        let words = try InboxAgentArguments.parse(arguments, after: index, values: own.union(["--library", "--out"]), usage: topicsUsage)
        if action == "show" || action == "publish", words["--topic"] == nil { throw AppError.validation("topics \(action) needs --topic <id>. Usage: \(topicsUsage)") }
        if action == "save", words["--draft"] == nil { throw AppError.validation("topics save needs --draft <draft.json>. Usage: \(topicsUsage)") }

        let (libraryRoot, output) = try topicsLibraryAndOutput(words: words, environment: environment)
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
        case "list":
            data = try encoder.encode(try service.list())
        case "show":
            let id = words["--topic"] ?? ""
            guard let shown = try service.show(topicID: id) else { throw AppError.validation("Topic \(id) does not exist in this Library") }
            data = try encoder.encode(shown)
        case "publish":
            let result = try ResearchTopicSyncCoordinator.publishTopic(
                topicID: words["--topic"] ?? "",
                service: service,
                scopeStore: scopeStore(environment),
                syncStore: syncStore(environment),
                publisher: topicPublisher(library: libraryRoot, service: service, environment: environment)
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
        do { return try JSONDecoder().decode(ResearchDraft.self, from: Data(contentsOf: URL(fileURLWithPath: path))) } catch {
            throw AppError.validation("--draft cannot be read as a \(ResearchContract.draftSchema) file: \(error.localizedDescription)")
        }
    }

    /// The one save path of `topics save` and `topics submit`. If this process acquires the writable lease it saves
    /// directly; if another SpinLab holds it, it hands the prepared draft and figures to that app and waits for its answer.
    static func saveResearch(
        draft: ResearchDraft, figures: URL?, libraryRoot: URL, service: ResearchTopicService, environment: Environment
    ) throws -> ResearchSaveResult {
        let leaseState = LibraryMigrationGuard.acquire(environment.lease, rootURL: libraryRoot)
        defer { environment.lease.release() }
        if leaseState == .writable {
            let keepLocal = (draft.localOnly == true) || ResearchTopicSyncCoordinator.authorizationIssue(
                topicID: draft.topic.id ?? "",
                libraryRoot: libraryRoot,
                scopeStore: scopeStore(environment),
                webRepo: webRepoURL(environment),
                isolation: environment.isolation
            ) != nil
            var result = try service.save(draft: draft, figuresFolder: figures, keepLocal: keepLocal)
            try environment.afterSaveBeforeSyncHook?()
            if ["saved", "alreadyStored"].contains(result.state) {
                do {
                    if let record = try ResearchTopicSyncCoordinator.afterSave(
                        saveResult: result,
                        draft: draft,
                        service: service,
                        scopeStore: scopeStore(environment),
                        syncStore: syncStore(environment),
                        webRepo: webRepoURL(environment),
                        isolation: environment.isolation
                    ) {
                        result.syncState = record.syncState.rawValue
                        if record.syncState == .syncPending, let topicID = result.topicID {
                            let bgActive = BackgroundPhoneIntake.isRecentlyActive(isolation: environment.isolation)
                            result.syncNote = bgActive
                                ? "Sync is pending and will be picked up automatically."
                                : "Sync is pending (no background collector is running; run `topics publish --topic \(topicID)` or open SpinLab to finish)."
                        } else if record.syncState == .savedHere {
                            result.syncNote = record.lastError
                        }
                    }
                } catch {
                    let knownPaths: [String] = ([
                        libraryRoot.path,
                        webRepoURL(environment)?.path,
                        syncStore(environment).directory.path,
                        scopeStore(environment).workDirectory.path
                    ] as [String?]).compactMap { $0 }
                    let redacted = ResearchTopicPublisher.redactErrorText(error.localizedDescription, knownPaths: knownPaths)
                    result.syncState = ResearchSyncState.savedHere.rawValue
                    result.syncNote = "The update is saved, but its sync decision could not be recorded (\(redacted)). Nothing left this machine."
                }
            }
            return result
        }
        if let blockReason = LibraryMigrationGuard.blockReason(rootURL: libraryRoot) {
            return ResearchSaveResult(state: "readOnly", topicID: draft.topic.id, problems: ["\(blockReason). Nothing was written."])
        }
        let requestsDir = environment.topicSaveRequestsDirectory
            ?? ResearchTopicSaveQueue.defaultRequestsDirectory(isolation: environment.isolation)
        var result = try ResearchTopicSaveQueue.submitAndWait(
            draft: draft, figuresFolder: figures, libraryRoot: libraryRoot, requestsDirectory: requestsDir,
            timeout: environment.topicSaveWaitTimeout, processingLimit: environment.topicSaveProcessingLimit
        )
        if ["saved", "alreadyStored"].contains(result.state), let topicID = result.topicID {
            do {
                if let record = try syncStore(environment).record(for: topicID),
                   let updateID = result.updateID,
                   record.latestUpdateID == updateID {
                    result.syncState = record.syncState.rawValue
                    if record.syncState == .savedHere { result.syncNote = record.lastError }
                } else {
                    result.syncState = ResearchSyncState.savedHere.rawValue
                    result.syncNote = result.syncNote ?? "The update is saved, but its sync decision could not be recorded. Nothing left this machine."
                }
            } catch {
                let knownPaths: [String] = ([
                    libraryRoot.path,
                    webRepoURL(environment)?.path,
                    syncStore(environment).directory.path,
                    scopeStore(environment).workDirectory.path
                ] as [String?]).compactMap { $0 }
                let redacted = ResearchTopicPublisher.redactErrorText(error.localizedDescription, knownPaths: knownPaths)
                result.syncState = ResearchSyncState.savedHere.rawValue
                result.syncNote = result.syncNote ?? "The update is saved, but its sync decision could not be recorded (\(redacted)). Nothing left this machine."
            }
        }
        return result
    }

    /// The Library a topics command works on and its `--out` file, both checked against the isolated folders.
    static func topicsLibraryAndOutput(words: InboxAgentArguments, environment: Environment) throws -> (library: URL, output: URL?) {
        _ = environment.configureRules()
        let path = words["--library"] ?? environment.settingsStore.load().rootPath
        guard let path, !path.isEmpty else { throw AppError.validation("topics needs a Library: give --library or choose one in SpinLab") }
        let libraryRoot = URL(fileURLWithPath: path, isDirectory: true)
        if let isolation = environment.isolation, !isolation.authorizesLibraryRoot(libraryRoot) {
            throw AppError.validation("Isolated test mode: --library must be the isolated Library")
        }
        let output = words["--out"].map { URL(fileURLWithPath: $0, isDirectory: false) }
        if let output {
            if InboxAgentArchivePlanner.isInside(output, of: libraryRoot) { throw AppError.validation("--out may not point into the Library") }
            if let isolation = environment.isolation, !isolation.authorizes(output) {
                throw AppError.validation("Isolated test mode: --out must be inside the isolated folders")
            }
        }
        return (libraryRoot, output)
    }
}
