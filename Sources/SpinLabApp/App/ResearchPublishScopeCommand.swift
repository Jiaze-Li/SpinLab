import Foundation
import SpinLabCore

/// Handles `topics publish-scope show | set | clear | confirm-isolated`.
/// `set` only leaves a waiting request; a person must confirm it inside SpinLab's Publish page.
/// `confirm-isolated` exists for automated tests in isolated launches only and is refused on normal launches.
enum ResearchPublishScopeCommand {
    static func run(arguments: [String], index: Int, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let usage = InboxAgentCommandLine.topicsUsage
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["show", "set", "clear", "confirm-isolated"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "publish-scope needs an action" : "Unknown publish-scope action \(action)") + ". Usage: \(usage)")
        }
        let own: Set<String> = action == "set" ? ["--remote", "--branch", "--site", "--audience", "--topics"] : []
        let words = try InboxAgentArguments.parse(arguments, after: index, values: own.union(["--library", "--out"]), usage: usage)
        if action == "set" {
            for name in ["--remote", "--branch", "--site", "--audience", "--topics"] where (words[name] ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                throw AppError.validation("topics publish-scope set needs \(name). Usage: \(usage)")
            }
        }
        let store = InboxAgentCommandLine.scopeStore(environment)
        let encoder = ResearchTopicStore.makeEncoder()
        let answer: InboxAgentCommandLine.PublishScopeAnswer
        switch action {
        case "show":
            answer = try show(words: words, store: store, environment: environment)
        case "clear":
            let clearedScope = try store.clear()
            let clearedRequest = try store.clearPendingRequest()
            answer = .init(state: (clearedScope || clearedRequest) ? "cleared" : "none", scope: nil, libraryMatches: nil, pendingRequest: nil)
        case "confirm-isolated":
            answer = try confirmIsolated(words: words, store: store, environment: environment)
        default:
            let request = try setScopeRequest(words: words, store: store, environment: environment)
            answer = .init(state: "pendingConfirmation", scope: nil, libraryMatches: true, pendingRequest: request)
        }
        let data = try encoder.encode(answer)
        if let path = words["--out"] {
            let output = URL(fileURLWithPath: path, isDirectory: false)
            if let isolation = environment.isolation, !isolation.authorizes(output) {
                throw AppError.validation("Isolated test mode: --out must be inside the isolated folders")
            }
            try data.write(to: output, options: .atomic)
            return (nil, 0)
        }
        return (String(decoding: data, as: UTF8.self), 0)
    }

    private static func show(
        words: InboxAgentArguments,
        store: ResearchPublishScopeStore,
        environment: InboxAgentCommandLine.Environment
    ) throws -> InboxAgentCommandLine.PublishScopeAnswer {
        let record = try store.load()
        let pending = try store.loadPendingRequest()
        var matches: Bool?
        if let path = words["--library"] ?? environment.settingsStore.load().rootPath, !path.isEmpty {
            let targetLibID = try? LibraryIdentityService.readLibraryId(rootURL: URL(fileURLWithPath: path, isDirectory: true))
            if let record {
                matches = targetLibID == record.libraryID
            } else if let pending {
                matches = targetLibID == pending.libraryID
            }
        }
        let state: String
        if let record {
            state = record.isConfirmedByPerson ? "authorized" : "unconfirmed"
        } else if pending != nil {
            state = "pendingConfirmation"
        } else {
            state = "none"
        }
        return .init(state: state, scope: record, libraryMatches: matches, pendingRequest: pending)
    }

    private static func confirmIsolated(
        words: InboxAgentArguments,
        store: ResearchPublishScopeStore,
        environment: InboxAgentCommandLine.Environment
    ) throws -> InboxAgentCommandLine.PublishScopeAnswer {
        guard environment.isolation != nil else {
            throw AppError.validation("topics publish-scope confirm-isolated is allowed in isolated launches only. Confirm the request in SpinLab's Publish page.")
        }
        if let path = words["--library"] ?? environment.settingsStore.load().rootPath, !path.isEmpty,
           let pending = try store.loadPendingRequest() {
            let targetLibID = try? LibraryIdentityService.readLibraryId(rootURL: URL(fileURLWithPath: path, isDirectory: true))
            guard targetLibID == pending.libraryID else {
                throw AppError.validation("The waiting publish authorization request is for another Library.")
            }
        }
        let confirmed = try store.confirmPendingRequest()
        return .init(state: "authorized", scope: confirmed, libraryMatches: true, pendingRequest: nil)
    }

    private static func setScopeRequest(
        words: InboxAgentArguments,
        store: ResearchPublishScopeStore,
        environment: InboxAgentCommandLine.Environment
    ) throws -> ResearchPublishScopeRequest {
        let (libraryRoot, _) = try InboxAgentCommandLine.topicsLibraryAndOutput(words: words, environment: environment)
        let remote = (words["--remote"] ?? "").trimmingCharacters(in: .whitespaces)
        let branch = (words["--branch"] ?? "").trimmingCharacters(in: .whitespaces)
        let site = (words["--site"] ?? "").trimmingCharacters(in: .whitespaces)
        let audience = (words["--audience"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        for problem in [ResearchPublishScopeRules.remoteProblem(remote), ResearchPublishScopeRules.branchProblem(branch), ResearchPublishScopeRules.siteProblem(site)] {
            if let problem { throw AppError.validation(problem) }
        }
        let repo = environment.settingsStore.load().webLibraryRepoPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let problem = ResearchPublishScopeRules.isolationProblem(remote: remote, site: site, webRepo: repo, isolation: environment.isolation) {
            throw AppError.validation(problem)
        }
        let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: environment.lease)
        if let reason = service.layoutRefusal() { throw AppError.validation(reason) }

        let topicsWord = (words["--topics"] ?? "").trimmingCharacters(in: .whitespaces)
        let allTopics = topicsWord == "all"
        let ids = allTopics ? [] : topicsWord.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !allTopics {
            let known = Set(try service.list().topics.map(\.id))
            if ids.isEmpty { throw AppError.validation("--topics is `all` or a comma-separated list of topic ids.") }
            if let unknown = ids.first(where: { !known.contains($0) }) { throw AppError.validation("Topic \(unknown) does not exist in this Library.") }
        }
        var libraryID = try LibraryIdentityService.readLibraryId(rootURL: libraryRoot)
        if libraryID == nil {
            let state = LibraryMigrationGuard.acquire(environment.lease, rootURL: libraryRoot)
            defer { environment.lease.release() }
            guard state == .writable else {
                throw AppError.validation("This Library has no identity yet and it is open elsewhere. Open it once in SpinLab, then request authorization again.")
            }
            libraryID = try LibraryIdentityService.ensureLibraryId(rootURL: libraryRoot, libraryStore: LibraryStore())
        }
        let request = ResearchPublishScopeRequest(
            libraryID: libraryID ?? "", remote: remote, branch: branch, site: site, audience: audience,
            allTopics: allTopics, topicIDs: ids, requestedAt: ISO8601DateFormatter().string(from: Date())
        )
        try store.savePendingRequest(request)
        return request
    }
}
