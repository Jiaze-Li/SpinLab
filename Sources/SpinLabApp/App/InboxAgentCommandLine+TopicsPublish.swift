import Foundation
import SpinLabCore

extension InboxAgentCommandLine {
    /// What `topics publish-scope` prints: `none`, `authorized` (with the record) or `cleared`.
    struct PublishScopeAnswer: Codable, Equatable {
        var schema = "spinlab.research-publish-scope-answer/v1"
        var state: String
        var scope: ResearchPublishScope?
        var libraryMatches: Bool?
    }

    static func scopeStore(_ environment: Environment) -> ResearchPublishScopeStore {
        ResearchPublishScopeStore(directory: environment.researchPublishDirectory
            ?? ResearchPublishScopeStore.defaultDirectory(isolation: environment.isolation))
    }

    static func syncStore(_ environment: Environment) -> ResearchTopicSyncStore {
        ResearchTopicSyncStore(directory: environment.researchPublishDirectory
            ?? ResearchPublishScopeStore.defaultDirectory(isolation: environment.isolation))
    }

    static func webRepoURL(_ environment: Environment) -> URL? {
        let repo = environment.settingsStore.load().webLibraryRepoPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (repo?.isEmpty ?? true) ? nil : URL(fileURLWithPath: repo ?? "", isDirectory: true)
    }

    static func topicPublisher(library: URL, service: ResearchTopicService, environment: Environment) -> ResearchTopicPublisher {
        return ResearchTopicPublisher(
            service: service, scopeStore: scopeStore(environment),
            webRepo: webRepoURL(environment),
            publishRootURL: environment.publishRootURL, isolation: environment.isolation,
            verifySeconds: environment.researchPublishVerifySeconds, verifyInterval: environment.researchPublishVerifyInterval
        )
    }

    /// `topics publish-scope show | set | clear`: the researcher's separate authorization to publish topics. `set` is only
    /// for the researcher's explicit decision (agents never choose a remote, site or audience themselves).
    static func publishScope(arguments: [String], index: Int, environment: Environment) throws -> (output: String?, exitCode: Int32) {
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["show", "set", "clear"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "publish-scope needs an action" : "Unknown publish-scope action \(action)") + ". Usage: \(topicsUsage)")
        }
        let own: Set<String> = action == "set" ? ["--remote", "--branch", "--site", "--audience", "--topics"] : []
        let words = try InboxAgentArguments.parse(arguments, after: index, values: own.union(["--library", "--out"]), usage: topicsUsage)
        if action == "set" {
            for name in ["--remote", "--branch", "--site", "--audience", "--topics"] where (words[name] ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                throw AppError.validation("topics publish-scope set needs \(name). Usage: \(topicsUsage)")
            }
        }
        let store = scopeStore(environment)
        let encoder = ResearchTopicStore.makeEncoder()
        let answer: PublishScopeAnswer
        switch action {
        case "show":
            let record = try store.load()
            var matches: Bool?
            if let record, let path = words["--library"] ?? environment.settingsStore.load().rootPath, !path.isEmpty {
                matches = (try? LibraryIdentityService.readLibraryId(rootURL: URL(fileURLWithPath: path, isDirectory: true))) == record.libraryID
            }
            answer = .init(state: record == nil ? "none" : "authorized", scope: record, libraryMatches: matches)
        case "clear":
            answer = .init(state: try store.clear() ? "cleared" : "none", scope: nil, libraryMatches: nil)
        default:
            answer = .init(state: "authorized", scope: try setScope(words: words, store: store, environment: environment), libraryMatches: true)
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

    private static func setScope(words: InboxAgentArguments, store: ResearchPublishScopeStore, environment: Environment) throws -> ResearchPublishScope {
        let (libraryRoot, _) = try topicsLibraryAndOutput(words: words, environment: environment)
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
                throw AppError.validation("This Library has no identity yet and it is open elsewhere. Open it once in SpinLab, then authorize again.")
            }
            libraryID = try LibraryIdentityService.ensureLibraryId(rootURL: libraryRoot, libraryStore: LibraryStore())
        }
        let scope = ResearchPublishScope(
            libraryID: libraryID ?? "", remote: remote, branch: branch, site: site, audience: audience,
            allTopics: allTopics, topicIDs: ids, authorizedAt: ISO8601DateFormatter().string(from: Date())
        )
        try store.save(scope)
        return scope
    }
}
