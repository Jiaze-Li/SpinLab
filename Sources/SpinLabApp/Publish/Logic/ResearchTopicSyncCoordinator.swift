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
            return "No publish authorization is confirmed. Only a person can confirm one in SpinLab's Publish page."
        }
        guard scope.isConfirmedByPerson else {
            return "The publish authorization has not been confirmed by a person in SpinLab's Publish page."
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
        let shown = try service.show(topicID: topicID)
        let storedUpdates = shown?.updates ?? []
        let existingRecord = try? syncStore.record(for: topicID)
        let alreadyReleased = existingRecord?.releasedUpdateIDSet ?? []
        let storedLocalOnlyIDs = Set(storedUpdates.filter { $0.localOnly == true && !alreadyReleased.contains($0.id) }.map(\.id))
        let thisUpdateStoredLocalOnly = storedLocalOnlyIDs.contains(updateID)
        // A screening result saved with the update shares its decision: both go out together or stay together.
        let savedIDs = [saveResult.screeningUpdateID, updateID].compactMap { $0 }

        if draft.localOnly == true || thisUpdateStoredLocalOnly {
            return try syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: updateID) { record in
                record.latestUpdateID = updateID
                for id in storedLocalOnlyIDs where !record.heldLocalUpdateIDs.contains(id) {
                    record.heldLocalUpdateIDs.append(id)
                }
                for id in savedIDs where !record.heldLocalUpdateIDs.contains(id) {
                    record.heldLocalUpdateIDs.append(id)
                }
                record.eligibleUpdateIDs.removeAll { $0 == updateID || storedLocalOnlyIDs.contains($0) }
                record.pendingUpdateID = nil
                record.syncState = .savedHere
                record.holdReason = draft.localOnly == true ? .localOnly : .heldBack
                record.lastError = draft.localOnly == true
                    ? "Marked local only. Nothing left this machine. \(releaseNote)"
                    : heldReason(topicID: topicID, heldIDs: [updateID])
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
                for id in storedLocalOnlyIDs where !record.heldLocalUpdateIDs.contains(id) {
                    record.heldLocalUpdateIDs.append(id)
                }
                if saveResult.state == "saved" {
                    for id in savedIDs where !record.heldLocalUpdateIDs.contains(id) { record.heldLocalUpdateIDs.append(id) }
                }
                record.eligibleUpdateIDs.removeAll { storedLocalOnlyIDs.contains($0) }
                record.pendingUpdateID = nil
                record.syncState = .savedHere
                record.holdReason = .unauthorized
                record.lastError = "\(issue) Nothing left this machine."
                record.lastAttemptAt = stamp
            }
        }

        let topicUpdateIDs = shown?.topic.updateIDs ?? [updateID]
        let currentTarget = try scopeStore.load()?.target

        return try syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: updateID) { record in
            record.latestUpdateID = updateID
            for id in storedLocalOnlyIDs where !record.heldLocalUpdateIDs.contains(id) {
                record.heldLocalUpdateIDs.append(id)
            }
            record.eligibleUpdateIDs.removeAll { record.heldLocalUpdateIDs.contains($0) }
            for id in savedIDs where !record.heldLocalUpdateIDs.contains(id) && !record.eligibleUpdateIDs.contains(id) {
                record.eligibleUpdateIDs.append(id)
            }
            let blocked = topicUpdateIDs.filter { id in
                record.heldLocalUpdateIDs.contains(id)
                    || (!record.eligibleUpdateIDs.contains(id) && record.syncedUpdateID != id)
            }
            if !blocked.isEmpty {
                record.pendingUpdateID = nil
                record.syncState = .savedHere
                record.holdReason = .heldBack
                record.lastError = heldReason(topicID: topicID, heldIDs: blocked)
                record.lastAttemptAt = stamp
                return
            }
            if saveResult.state == "alreadyStored",
               record.syncState == .onlineDataMatches || record.syncState == .pageReadable,
               record.syncedUpdateID == updateID,
               record.target != nil, record.target == currentTarget {
                record.pendingUpdateID = nil
                record.holdReason = nil
                record.lastError = nil
                return
            }
            record.pendingUpdateID = updateID
            record.syncState = .syncPending
            record.holdReason = nil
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
        verifyOnly: String? = nil,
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
        // Read before the check below; `publish` refuses when the authorization points elsewhere by then.
        let target = (try? scopeStore.load())?.target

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
                record.holdReason = .unauthorized
                record.lastError = reason
                record.lastAttemptAt = stamp
            }
            return .init(
                state: "localOnly", topicID: topicID, updateID: expectedUpdateID.isEmpty ? nil : expectedUpdateID,
                reason: reason, syncState: .savedHere, pageReadable: "notVerified", holdReason: .unauthorized
            )
        }

        let existing: ResearchTopicSyncRecord?
        do {
            existing = try syncStore.record(for: topicID)
        } catch {
            let detail = ResearchSyncDecision.redactedError(error, knownPaths: [service.rootURL.path, publisher.webRepo?.path, syncStore.directory.path, scopeStore.workDirectory.path])
            return ResearchSyncDecision.unrecordedPublishResult(
                topicID: topicID,
                updateID: expectedUpdateID.isEmpty ? nil : expectedUpdateID,
                detail: detail
            )
        }

        guard let existing else {
            let reason = heldReason(topicID: topicID, heldIDs: shown.topic.updateIDs)
            return .init(
                state: "localOnly", topicID: topicID, updateID: expectedUpdateID.isEmpty ? nil : expectedUpdateID,
                reason: reason, syncState: .savedHere, pageReadable: "notVerified", holdReason: .heldBack
            )
        }

        if let verifyOnly {
            guard !verifyOnly.isEmpty, expectedUpdateID == verifyOnly, existing.latestUpdateID == verifyOnly,
                  existing.libraryID == libraryID,
                  [.pushed, .onlineDataMatches, .pageReadable].contains(existing.syncState),
                  let target, existing.target == nil || existing.target == target,
                  existing.updateLink == target.site.replacingOccurrences(of: "/+$", with: "", options: .regularExpression) + "/topics.html?topic=\(topicID)&update=\(verifyOnly)" else {
                return .init(state: "refused", topicID: topicID, reason: "Only the latest pushed update at the authorized site can be verified.")
            }
        }
        let released = existing.releasedUpdateIDSet
        let storedLocalOnlyIDs = Set(shown.updates.filter { $0.localOnly == true && !released.contains($0.id) }.map(\.id))
        let blocked = shown.topic.updateIDs.filter { id in
            !released.contains(id) && (
                storedLocalOnlyIDs.contains(id)
                || existing.heldLocalUpdateIDs.contains(id)
                || (!existing.eligibleUpdateIDs.contains(id) && existing.syncedUpdateID != id)
            )
        }
        if !blocked.isEmpty {
            let reason = heldReason(topicID: topicID, heldIDs: blocked)
            _ = try? syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: expectedUpdateID) { record in
                if record.latestUpdateID.isEmpty { record.latestUpdateID = expectedUpdateID }
                record.pendingUpdateID = nil
                record.syncState = .savedHere
                record.holdReason = .heldBack
                record.lastError = reason
                record.lastAttemptAt = stamp
            }
            return .init(
                state: "localOnly", topicID: topicID, updateID: expectedUpdateID.isEmpty ? nil : expectedUpdateID,
                reason: reason, syncState: .savedHere, pageReadable: "notVerified", holdReason: .heldBack
            )
        }

        var result = try publisher.publish(topicID: topicID, expectedUpdateIDs: shown.topic.updateIDs, expectedTarget: target, verifyOnly: verifyOnly)
        if verifyOnly != nil && !["pushed", "pageVerified"].contains(result.state) { return result }
        result.updateID = result.updateID ?? (expectedUpdateID.isEmpty ? nil : expectedUpdateID)
        result.syncState = result.syncState ?? ResearchTopicPublisher.syncState(for: result.state)
        result.pageReadable = result.pageReadable ?? "notVerified"

        var recorded = false
        let updated = try? syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: expectedUpdateID) { record in
            if verifyOnly != nil && record != existing { return }
            recorded = true
            if record.outranks(result, startedFrom: existing, updateID: expectedUpdateID, at: target) { return }
            record.lastAttemptAt = stamp
            if let target { record.setTarget(target) }
            if let link = result.topicLink {
                record.topicLink = link
                record.updateLink = result.updateLink ?? (expectedUpdateID.isEmpty ? nil : "\(link)&update=\(expectedUpdateID)")
            }
            if !record.latestUpdateID.isEmpty, record.latestUpdateID != expectedUpdateID {
                // A newer update was saved while this publish ran; never mark the newer judgement synced,
                // and never lift a localOnly/held judgement to syncPending.
                if record.syncState != .savedHere {
                    record.syncState = .syncPending
                    record.pendingUpdateID = record.latestUpdateID
                }
                if result.state != "pageVerified" {
                    record.lastError = result.reason
                }
                return
            }
            record.latestUpdateID = expectedUpdateID
            let resolvedPageReadable = result.pageReadable ?? "notVerified"
            let isPageReadable = result.state == "pageVerified" && resolvedPageReadable == "readable"
            record.syncState = ResearchTopicPublisher.syncState(for: result.state, pageReadable: resolvedPageReadable)
            record.pageReadableVerified = isPageReadable
            record.pageReadableStatus = resolvedPageReadable
            record.lastError = isPageReadable ? nil : result.reason
            if result.state == "pageVerified" {
                record.syncedUpdateID = expectedUpdateID
                record.pendingUpdateID = nil
                record.syncedAt = stamp
            } else if result.state == "localOnly" || result.state == "refused" || result.missing != nil || result.accessDenied == true {
                record.pendingUpdateID = nil
            } else {
                record.pendingUpdateID = expectedUpdateID
            }
        }
        if verifyOnly != nil && (!recorded || updated == nil) {
            throw AppError.validation("The sync record changed or could not be saved. Check the current status before verifying again.")
        }
        return result
    }

    /// Recovers every topic with `syncPending` or `pushed` state for `libraryRoot`.
    /// A failure on one topic is recorded on that topic and recovery continues with the remaining topics.
    @discardableResult
    static func recoverPending(
        libraryRoot: URL,
        service: ResearchTopicService,
        scopeStore: ResearchPublishScopeStore,
        syncStore: ResearchTopicSyncStore,
        publisher: ResearchTopicPublisher,
        now: () -> Date = Date.init
    ) throws -> [ResearchPublishResult] {
        let libraryID = (try LibraryIdentityService.readLibraryId(rootURL: libraryRoot)) ?? ""
        let pending = try syncStore.pendingTopics(for: libraryID)
        let knownPaths: [String] = [libraryRoot.path, publisher.webRepo?.path, scopeStore.workDirectory.path].compactMap { $0 }
        var results: [ResearchPublishResult] = []
        for record in pending {
            do {
                results.append(try publishTopic(
                    topicID: record.topicID,
                    service: service,
                    scopeStore: scopeStore,
                    syncStore: syncStore,
                    publisher: publisher,
                    now: now
                ))
            } catch {
                let redacted = ResearchTopicPublisher.redactErrorText(error.localizedDescription, knownPaths: knownPaths)
                let stamp = ISO8601DateFormatter().string(from: now())
                _ = try? syncStore.update(topicID: record.topicID, libraryID: libraryID, initialUpdateID: record.latestUpdateID) { item in
                    item.syncState = .syncPending
                    item.lastError = redacted
                    item.lastAttemptAt = stamp
                }
                results.append(.init(
                    state: "savedLocally",
                    topicID: record.topicID,
                    updateID: record.pendingUpdateID ?? (record.latestUpdateID.isEmpty ? nil : record.latestUpdateID),
                    reason: redacted,
                    syncState: .syncPending,
                    pageReadable: "notVerified"
                ))
            }
        }
        return results
    }

    /// Releases held-back or unrecorded updates for `topicID` after a person confirms in SpinLab's
    /// Publish page, then immediately syncs the topic under the current authorization.
    /// Never called by an agent command.
    static func releaseHeldUpdates(
        topicID: String,
        updateIDs: [String],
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
        let expectedUpdateID = shown.topic.updateIDs.last ?? ""
        if let issue = authorizationIssue(
            topicID: topicID,
            libraryRoot: service.rootURL,
            scopeStore: scopeStore,
            webRepo: publisher.webRepo,
            isolation: publisher.isolation
        ) {
            return .init(
                state: "localOnly",
                topicID: topicID,
                updateID: expectedUpdateID.isEmpty ? nil : expectedUpdateID,
                reason: "\(issue) Nothing was released and nothing left this machine.",
                syncState: .savedHere,
                pageReadable: "notVerified",
                holdReason: .unauthorized
            )
        }
        let libraryID = (try? LibraryIdentityService.readLibraryId(rootURL: service.rootURL)) ?? ""
        let validIDs = updateIDs.filter { shown.topic.updateIDs.contains($0) }
        guard !validIDs.isEmpty else {
            return .init(
                state: "localOnly",
                topicID: topicID,
                updateID: expectedUpdateID.isEmpty ? nil : expectedUpdateID,
                reason: "No updates were selected to release. Nothing was released and nothing left this machine.",
                syncState: .savedHere,
                pageReadable: "notVerified",
                holdReason: .heldBack
            )
        }
        try syncStore.update(topicID: topicID, libraryID: libraryID, initialUpdateID: expectedUpdateID) { record in
            var released = record.releasedUpdateIDs ?? []
            for id in validIDs {
                if !released.contains(id) { released.append(id) }
                if !record.eligibleUpdateIDs.contains(id) { record.eligibleUpdateIDs.append(id) }
                record.heldLocalUpdateIDs.removeAll { $0 == id }
            }
            record.releasedUpdateIDs = released
            if record.latestUpdateID.isEmpty { record.latestUpdateID = expectedUpdateID }
            record.pendingUpdateID = expectedUpdateID.isEmpty ? nil : expectedUpdateID
            record.syncState = .syncPending
            record.holdReason = nil
            record.lastError = nil
        }
        return try publishTopic(
            topicID: topicID,
            service: service,
            scopeStore: scopeStore,
            syncStore: syncStore,
            publisher: publisher,
            now: now
        )
    }

    /// Retry entry for a person clicking **Retry** on SpinLab's Publish page.
    /// Re-checks authorization first. If the topic has no sync record yet (and reading the sync store
    /// succeeded cleanly) and none of its updates are marked `localOnly`, releases and syncs those
    /// unrecorded updates under the confirmed authorization. Never called by an agent command
    /// (`publishTopic` stays fail-closed for CLI callers).
    static func retryFromPublishPage(
        topicID: String,
        service: ResearchTopicService,
        scopeStore: ResearchPublishScopeStore,
        syncStore: ResearchTopicSyncStore,
        publisher: ResearchTopicPublisher,
        now: () -> Date = Date.init
    ) throws -> ResearchPublishResult {
        let existing: ResearchTopicSyncRecord?
        do {
            existing = try syncStore.record(for: topicID)
        } catch {
            return try publishTopic(
                topicID: topicID,
                service: service,
                scopeStore: scopeStore,
                syncStore: syncStore,
                publisher: publisher,
                now: now
            )
        }
        if existing == nil,
           let shown = try service.show(topicID: topicID),
           !shown.topic.updateIDs.isEmpty,
           shown.updates.allSatisfy({ $0.localOnly != true }) {
            return try releaseHeldUpdates(
                topicID: topicID,
                updateIDs: shown.topic.updateIDs,
                service: service,
                scopeStore: scopeStore,
                syncStore: syncStore,
                publisher: publisher,
                now: now
            )
        }
        return try publishTopic(
            topicID: topicID,
            service: service,
            scopeStore: scopeStore,
            syncStore: syncStore,
            publisher: publisher,
            now: now
        )
    }

    private static let releaseNote = "A person can release it from SpinLab's Publish page."

    private static func heldReason(topicID: String, heldIDs: [String]) -> String {
        "Topic \(topicID) contains update(s) kept local or without a recorded sync decision (\(heldIDs.joined(separator: ", "))) and will not be carried out by a later publish. Nothing left this machine. \(releaseNote)"
    }
}
