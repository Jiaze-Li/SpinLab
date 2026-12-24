import Foundation
import SpinLabCore

/// The open app's one entry to research topic publishing: puts the stores, the topic service and the publisher together
/// for one Library, Web Repository and publish data folder, so the Publish page state never opens a store itself.
/// The decisions stay in `ResearchTopicSyncCoordinator` and `ResearchSyncDecision`.
struct ResearchPublishActions: Sendable {
    let libraryRoot: URL
    let webRepo: URL?
    let directory: URL
    let isolation: IsolatedLaunch.Configuration?

    /// - Parameters:
    ///   - webRepoPath: the path as set in SpinLab; blank counts as not set.
    ///   - directory: where the authorization and sync records live; nil uses this launch's own data folder.
    init(libraryRoot: URL, webRepoPath: String?, directory: URL?, isolation: IsolatedLaunch.Configuration?) {
        self.libraryRoot = libraryRoot
        let trimmedRepo = webRepoPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.webRepo = (trimmedRepo?.isEmpty == false) ? trimmedRepo.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
        self.directory = directory ?? Self.defaultDirectory(isolation: isolation)
        self.isolation = isolation
    }

    static func defaultDirectory(isolation: IsolatedLaunch.Configuration?) -> URL {
        ResearchPublishScopeStore.defaultDirectory(isolation: isolation)
    }

    private var scopeStore: ResearchPublishScopeStore { ResearchPublishScopeStore(directory: directory) }
    private var syncStore: ResearchTopicSyncStore { ResearchTopicSyncStore(directory: directory) }
    private var service: ResearchTopicService {
        ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()))
    }

    private func publisher(publishRootURL: URL) -> ResearchTopicPublisher {
        ResearchTopicPublisher(
            service: service,
            scopeStore: scopeStore,
            webRepo: webRepo,
            publishRootURL: publishRootURL,
            isolation: isolation
        )
    }

    // MARK: After a save

    func authorizationIssue(topicID: String) -> String? {
        ResearchTopicSyncCoordinator.authorizationIssue(
            topicID: topicID,
            libraryRoot: libraryRoot,
            scopeStore: scopeStore,
            webRepo: webRepo,
            isolation: isolation
        )
    }

    func recordAfterSave(into result: inout ResearchSaveResult, draft: ResearchDraft) -> ResearchTopicSyncRecord? {
        ResearchSyncDecision.recordAfterSave(
            into: &result,
            draft: draft,
            service: service,
            scopeStore: scopeStore,
            syncStore: syncStore,
            webRepo: webRepo,
            isolation: isolation,
            backgroundActive: true
        )
    }

    // MARK: Sending

    func sync(topicID: String, publishRootURL: URL) throws -> ResearchPublishResult {
        let publisher = publisher(publishRootURL: publishRootURL)
        return try ResearchTopicSyncCoordinator.publishTopic(
            topicID: topicID,
            service: publisher.service,
            scopeStore: publisher.scopeStore,
            syncStore: syncStore,
            publisher: publisher
        )
    }

    /// Only for a person's **Retry** on the Publish page.
    func retryFromPublishPage(topicID: String, publishRootURL: URL) throws -> ResearchPublishResult {
        let publisher = publisher(publishRootURL: publishRootURL)
        return try ResearchTopicSyncCoordinator.retryFromPublishPage(
            topicID: topicID,
            service: publisher.service,
            scopeStore: publisher.scopeStore,
            syncStore: syncStore,
            publisher: publisher
        )
    }

    /// Only for a person's confirmed release on the Publish page.
    func releaseHeldUpdates(topicID: String, updateIDs: [String], publishRootURL: URL) throws -> ResearchPublishResult {
        let publisher = publisher(publishRootURL: publishRootURL)
        return try ResearchTopicSyncCoordinator.releaseHeldUpdates(
            topicID: topicID,
            updateIDs: updateIDs,
            service: publisher.service,
            scopeStore: publisher.scopeStore,
            syncStore: syncStore,
            publisher: publisher
        )
    }

    func recoverPending(publishRootURL: URL) throws {
        let publisher = publisher(publishRootURL: publishRootURL)
        try ResearchTopicSyncCoordinator.recoverPending(
            libraryRoot: libraryRoot,
            service: publisher.service,
            scopeStore: publisher.scopeStore,
            syncStore: syncStore,
            publisher: publisher
        )
    }

    // MARK: Authorization (a person's actions on the Publish page)

    static func confirmPendingRequest(matching expected: ResearchPublishScopeRequest, in directory: URL) throws {
        _ = try ResearchPublishScopeStore(directory: directory).confirmPendingRequest(matching: expected)
    }

    static func dismissPendingRequest(in directory: URL) throws {
        try ResearchPublishScopeStore(directory: directory).clearPendingRequest()
    }

    /// Removes the authorization and any waiting request. Returns whether there was either.
    static func revokeAuthorization(in directory: URL) throws -> Bool {
        let store = ResearchPublishScopeStore(directory: directory)
        let cleared = try store.clear()
        let clearedPending = try store.clearPendingRequest()
        return cleared || clearedPending
    }
}
