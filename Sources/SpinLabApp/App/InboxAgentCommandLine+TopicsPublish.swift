import Foundation
import SpinLabCore

extension InboxAgentCommandLine {
    /// What `topics publish-scope` prints: `none`, `pendingConfirmation`, `unconfirmed`, `authorized` or `cleared`.
    struct PublishScopeAnswer: Codable, Equatable {
        var schema = "spinlab.research-publish-scope-answer/v1"
        /// The Library `show` compared the authorization with; nil when there is none.
        var library: String? = nil
        var state: String
        var scope: ResearchPublishScope?
        var libraryMatches: Bool?
        var pendingRequest: ResearchPublishScopeRequest? = nil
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
        ResearchTopicPublisher(
            service: service, scopeStore: scopeStore(environment),
            webRepo: webRepoURL(environment),
            publishRootURL: environment.publishRootURL, isolation: environment.isolation,
            verifySeconds: environment.researchPublishVerifySeconds, verifyInterval: environment.researchPublishVerifyInterval
        )
    }

    static func publishScope(arguments: [String], index: Int, environment: Environment) throws -> (output: String?, exitCode: Int32) {
        try ResearchPublishScopeCommand.run(arguments: arguments, index: index, environment: environment)
    }
}
