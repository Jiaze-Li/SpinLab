import Foundation
import SpinLabCore

/// Single decision and coordination point for syncing saved research updates (#710).
///
/// Both `topics save` / `topics submit` (when the command holds the Library write lease) and
/// `ResearchTopicSaveQueue` in the open app call `afterSave` after a completed save, and
/// `publishTopic` / `recoverPending` execute the actual publish through `ResearchTopicPublisher`.
enum ResearchTopicSyncCoordinator {
    /// Checks whether the recorded publish authorization allows syncing `topicID` of `libraryRoot`
    /// to `webRepo`. Returns `nil` when authorized, or a human-readable reason when kept local.
    static func authorizationIssue(
        topicID: String,
        libraryRoot: URL,
        scopeStore: ResearchPublishScopeStore,
        webRepo: URL?,
        isolation: IsolatedLaunch.Configuration?
    ) -> String? {
        let scope: ResearchPublishScope?
        do { scope = try scopeStore.load() } catch {
            return "The publish authorization cannot be read (\(error.localizedDescription))."
        }
        guard let scope else {
            return "No publish authorization is recorded. Only the researcher can give one, with `topics publish-scope set`."
        }
        let libraryID: String?
        do { libraryID = try LibraryIdentityService.readLibraryId(rootURL: libraryRoot) } catch {
            return "This Library's identity cannot be read (\(error.localizedDescription))."
        }
        guard libraryID == scope.libraryID else {
            return "The authorization was given for another Library."
        }
        guard scope.covers(topicID: topicID) else {
            return "Topic \(topicID) is not covered by the authorization."
        }
        for problem in [
            ResearchPublishScopeRules.remoteProblem(scope.remote),
            ResearchPublishScopeRules.branchProblem(scope.branch),
            ResearchPublishScopeRules.siteProblem(scope.site),
        ] {
            if let problem { return "The recorded authorization is not usable: \(problem)" }
        }
        guard let webRepo, !webRepo.path.isEmpty, FileManager.default.fileExists(atPath: webRepo.path) else {
            return "No Web Repository is set in SpinLab, or it does not exist."
        }
        if let problem = ResearchPublishScopeRules.isolationProblem(
            remote: scope.remote, site: scope.site, webRepo: webRepo, isolation: isolation
        ) {
            return problem
        }
        return nil
    }

    /// Decides after a completed save (`saved` or `alreadyStored`) whether the topic should sync
    /// or stay local, and records the lasting state in `syncStore`.
    @discardableResult
    static func afterSave(
        saveResult: ResearchSaveResult,
        draft: ResearchDraft,
        service: ResearchTopicService,
        scopeStore: ResearchPublishScopeStore,
        syncStore: ResearchTopicSyncStore,
        webRepo: URL?,
        isolation: IsolatedLaunch.Configuration?,
        now: () -> Date = Date.init
    ) throws -> ResearchTopicSyncRecord? {
        guard ["saved", "alreadyStored"].contains(saveResult.state),
              let topicID = saveResult.topicID,
              let updateID = saveResult.updateID else {
            return nil
        }

        let libraryID = (try? LibraryIdentityService.readLibraryId(rootURL: service.rootURL)) ?? ""
        let stamp = ISO8601DateFormatter().string(from: now())

        if draft.localOnly == true {
            return try syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: updateID) { record in
                record.latestUpdateID = updateID
                if !record.heldLocalUpdateIDs.contains(updateID) {
                    record.heldLocalUpdateIDs.append(updateID)
                }
                record.pendingUpdateID = nil
                record.syncState = .savedHere
                record.lastError = "Marked local only. Nothing left this machine."
                record.lastAttemptAt = stamp
            }
        }

        if let issue = authorizationIssue(
            topicID: topicID,
            libraryRoot: service.rootURL,
            scopeStore: scopeStore,
            webRepo: webRepo,
            isolation: isolation
        ) {
            return try syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: updateID) { record in
                record.latestUpdateID = updateID
                if saveResult.state == "saved", !record.heldLocalUpdateIDs.contains(updateID) {
                    record.heldLocalUpdateIDs.append(updateID)
                }
                record.pendingUpdateID = nil
                record.syncState = .savedHere
                record.lastError = "\(issue) Nothing left this machine."
                record.lastAttemptAt = stamp
            }
        }

        let shown = try service.show(topicID: topicID)
        let topicUpdateIDs = shown?.topic.updateIDs ?? [updateID]

        return try syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: updateID) { record in
            record.latestUpdateID = updateID
            let held = topicUpdateIDs.filter { record.heldLocalUpdateIDs.contains($0) }
            if !held.isEmpty {
                record.pendingUpdateID = nil
                record.syncState = .savedHere
                record.lastError = heldReason(topicID: topicID, heldIDs: held)
                record.lastAttemptAt = stamp
                return
            }
            if saveResult.state == "alreadyStored",
               record.syncState == .onlineDataMatches,
               record.syncedUpdateID == updateID {
                record.pendingUpdateID = nil
                record.lastError = nil
                return
            }
            record.pendingUpdateID = updateID
            record.syncState = .syncPending
            record.lastError = nil
        }
    }

    /// Re-checks authorization and held-back updates, then publishes `topicID` through `publisher`
    /// and updates `syncStore` without allowing an older job to overwrite a newer judgement.
    static func publishTopic(
        topicID: String,
        service: ResearchTopicService,
        scopeStore: ResearchPublishScopeStore,
        syncStore: ResearchTopicSyncStore,
        publisher: ResearchTopicPublisher,
        now: () -> Date = Date.init
    ) throws -> ResearchPublishResult {
        if let reason = service.layoutRefusal() {
            return .init(state: "refused", topicID: topicID, reason: reason, syncState: .savedHere, pageReadable: "notVerified")
        }
        guard let shown = try service.show(topicID: topicID) else {
            return .init(state: "refused", topicID: topicID, reason: "Topic \(topicID) does not exist in this Library.", syncState: .savedHere, pageReadable: "notVerified")
        }
        let libraryID = (try? LibraryIdentityService.readLibraryId(rootURL: service.rootURL)) ?? ""
        let expectedUpdateID = shown.topic.updateIDs.last ?? ""
        let stamp = ISO8601DateFormatter().string(from: now())

        if let issue = authorizationIssue(
            topicID: topicID,
            libraryRoot: service.rootURL,
            scopeStore: scopeStore,
            webRepo: publisher.webRepo,
            isolation: publisher.isolation
        ) {
            let reason = "\(issue) Nothing left this machine."
            _ = try? syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: expectedUpdateID) { record in
                if record.latestUpdateID.isEmpty { record.latestUpdateID = expectedUpdateID }
                record.pendingUpdateID = nil
                record.syncState = .savedHere
                record.lastError = reason
                record.lastAttemptAt = stamp
            }
            return .init(
                state: "localOnly", topicID: topicID, updateID: expectedUpdateID.isEmpty ? nil : expectedUpdateID,
                reason: reason, syncState: .savedHere, pageReadable: "notVerified"
            )
        }

        let existing = try syncStore.record(for: topicID)
        let held = shown.topic.updateIDs.filter { existing?.heldLocalUpdateIDs.contains($0) == true }
        if !held.isEmpty {
            let reason = heldReason(topicID: topicID, heldIDs: held)
            _ = try? syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: expectedUpdateID) { record in
                if record.latestUpdateID.isEmpty { record.latestUpdateID = expectedUpdateID }
                record.pendingUpdateID = nil
                record.syncState = .savedHere
                record.lastError = reason
                record.lastAttemptAt = stamp
            }
            return .init(
                state: "localOnly", topicID: topicID, updateID: expectedUpdateID.isEmpty ? nil : expectedUpdateID,
                reason: reason, syncState: .savedHere, pageReadable: "notVerified"
            )
        }

        var result = try publisher.publish(topicID: topicID)
        result.updateID = result.updateID ?? (expectedUpdateID.isEmpty ? nil : expectedUpdateID)
        result.syncState = result.syncState ?? ResearchTopicPublisher.syncState(for: result.state)
        result.pageReadable = result.pageReadable ?? "notVerified"

        _ = try? syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: expectedUpdateID) { record in
            record.lastAttemptAt = stamp
            if let link = result.topicLink {
                record.topicLink = link
                record.updateLink = result.updateLink ?? (expectedUpdateID.isEmpty ? nil : "\(link)&update=\(expectedUpdateID)")
            }
            if !record.latestUpdateID.isEmpty, record.latestUpdateID != expectedUpdateID {
                // A newer update was saved while this publish ran; never mark the newer judgement synced.
                record.syncState = .syncPending
                record.pendingUpdateID = record.latestUpdateID
                record.lastError = result.state == "pageVerified" ? nil : result.reason
                return
            }
            record.latestUpdateID = expectedUpdateID
            record.syncState = ResearchTopicPublisher.syncState(for: result.state)
            record.lastError = result.state == "pageVerified" ? nil : result.reason
            if result.state == "pageVerified" {
                record.syncedUpdateID = expectedUpdateID
                record.pendingUpdateID = nil
                record.syncedAt = stamp
            } else if result.state == "localOnly" || result.state == "refused" || result.missing != nil {
                record.pendingUpdateID = nil
            } else {
                record.pendingUpdateID = expectedUpdateID
            }
        }
        return result
    }

    /// Recovers every topic with `syncPending` or `pushed` state for `libraryRoot`.
    @discardableResult
    static func recoverPending(
        libraryRoot: URL,
        service: ResearchTopicService,
        scopeStore: ResearchPublishScopeStore,
        syncStore: ResearchTopicSyncStore,
        publisher: ResearchTopicPublisher,
        now: () -> Date = Date.init
    ) throws -> [ResearchPublishResult] {
        let libraryID = try LibraryIdentityService.readLibraryId(rootURL: libraryRoot)
        let pending = try syncStore.pendingTopics(for: libraryID)
        var results: [ResearchPublishResult] = []
        for record in pending {
            results.append(try publishTopic(
                topicID: record.topicID,
                service: service,
                scopeStore: scopeStore,
                syncStore: syncStore,
                publisher: publisher,
                now: now
            ))
        }
        return results
    }

    private static func heldReason(topicID: String, heldIDs: [String]) -> String {
        "Topic \(topicID) contains update(s) kept local (\(heldIDs.joined(separator: ", "))) and will not be carried out by a later publish. Nothing left this machine."
    }
}
