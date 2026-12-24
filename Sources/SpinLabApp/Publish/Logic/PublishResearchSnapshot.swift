import Foundation
import SpinLabCore

/// One claim shown inside the release confirmation sheet so a person can judge the actual content.
struct PublishHeldClaimItem: Equatable, Identifiable, Sendable {
    let id: String
    let text: String
    let stateLabel: String
}

/// One held-back, local-only, or unrecorded update listed on the Publish page so a person can review and release it.
struct PublishHeldUpdateItem: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let summary: String
    let judgement: String
    let claims: [PublishHeldClaimItem]
    let figureCount: Int
    let reason: String
    /// Everything of the update that becomes public on release, in words (#742).
    var sections: [PublishHeldPreviewSection] = []
    var figures: [PublishHeldFigureItem] = []
}

/// Read-only view row for one research topic on the Publish page.
/// Built straight from `ResearchTopicService` and `ResearchTopicSyncStore` — adds no second status store.
struct PublishResearchTopicRow: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let syncState: ResearchSyncState
    let pageReadableVerified: Bool
    /// Tri-state from #725: `"readable"`, `"notReadable"`, or `"notVerified"`.
    let pageReadableStatus: String
    let statusReason: String?
    let lastAttemptAt: String?
    let syncedAt: String?
    let topicLink: String?
    let updateLink: String?
    let heldUpdates: [PublishHeldUpdateItem]
    var question: String? = nil
    /// Set when the updates could not be read: what is held is then known from the sync record only and cannot be previewed.
    var readError: String? = nil

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    var stateLabel: String {
        PublishResearchPresentation.stateLabel(for: syncState)
    }

    var pageReadableLabel: String {
        PublishResearchPresentation.pageReadableText(for: pageReadableStatus, verified: pageReadableVerified)
    }

    var directLink: URL? {
        guard let raw = (updateLink ?? topicLink)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    /// Nothing is released that a person could not read here first.
    var canRelease: Bool {
        !heldUpdates.isEmpty && readError == nil
    }

    var isFailure: Bool {
        if readError != nil { return true }
        if pageReadableStatus == "notReadable" { return true }
        return (syncState == .syncPending || syncState == .pushed) && statusReason != nil && !statusReason!.isEmpty
    }
}

/// Snapshot of research publish authorization, waiting request, and per-topic sync rows.
struct PublishResearchSnapshot: Equatable, Sendable {
    var openLibraryID: String?
    var scope: ResearchPublishScope?
    var pendingRequest: ResearchPublishScopeRequest?
    var scopeLoadError: String?
    var syncLoadError: String?
    var libraryLoadError: String?
    var rows: [PublishResearchTopicRow] = []

    static func load(
        libraryRootPath: String?,
        publishDirectory: URL,
        fileManager: FileManager = .default,
        showTopic: (ResearchTopicService, String) throws -> ResearchTopicShow? = { try $0.show(topicID: $1) }
    ) -> PublishResearchSnapshot {
        let scopeStore = ResearchPublishScopeStore(directory: publishDirectory, fileManager: fileManager)
        let syncStore = ResearchTopicSyncStore(directory: publishDirectory, fileManager: fileManager)
        var snapshot = PublishResearchSnapshot()

        do {
            snapshot.scope = try scopeStore.load()
        } catch {
            snapshot.scopeLoadError = "Could not read the publish authorization: \(error.localizedDescription)"
        }

        do {
            snapshot.pendingRequest = try scopeStore.loadPendingRequest()
        } catch {
            let msg = "Could not read the waiting authorization request: \(error.localizedDescription)"
            snapshot.scopeLoadError = snapshot.scopeLoadError.map { "\($0) \(msg)" } ?? msg
        }

        let currentTarget = snapshot.scope.flatMap { $0.isConfirmedByPerson ? $0.target : nil }

        var syncRecords: [String: ResearchTopicSyncRecord] = [:]
        do {
            syncRecords = try syncStore.loadAll()
        } catch {
            snapshot.syncLoadError = "Could not read topic sync status: \(error.localizedDescription)"
        }

        let trimmedLibrary = libraryRootPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var libraryID: String?
        var libraryTopics: [ResearchTopicSummary] = []
        var service: ResearchTopicService?
        if !trimmedLibrary.isEmpty {
            let rootURL = URL(fileURLWithPath: trimmedLibrary, isDirectory: true)
            libraryID = try? LibraryIdentityService.readLibraryId(rootURL: rootURL)
            snapshot.openLibraryID = libraryID
            let svc = ResearchTopicService(rootURL: rootURL, assets: LibraryAssetService(libraryStore: LibraryStore()))
            service = svc
            if let refusal = svc.layoutRefusal() {
                snapshot.libraryLoadError = refusal
            } else {
                do {
                    libraryTopics = try svc.list().topics
                } catch {
                    snapshot.libraryLoadError = "Could not read research topics from this Library: \(error.localizedDescription)"
                }
            }
        }

        var seenIDs = Set<String>()
        var rows: [PublishResearchTopicRow] = []

        for topicSummary in libraryTopics {
            seenIDs.insert(topicSummary.id)
            let record = syncRecords[topicSummary.id]
            var shown: ResearchTopicShow?
            var readError: String?
            do {
                if let service { shown = try showTopic(service, topicSummary.id) }
                if shown == nil { readError = PublishResearchPresentation.unreadableTopicText(nil) }
            } catch {
                readError = PublishResearchPresentation.unreadableTopicText(error)
            }
            let updatesByID = Dictionary(uniqueKeysWithValues: (shown?.updates ?? []).map { ($0.id, $0) })
            let linesByID = Dictionary(topicSummary.updates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let released = record?.releasedUpdateIDSet ?? []
            let heldSet = Set(record?.heldLocalUpdateIDs ?? [])
            let eligibleSet = Set(record?.eligibleUpdateIDs ?? [])
            // When the topic cannot be read, the list and the sync record still say which updates are held.
            var topicUpdateIDs = shown?.topic.updateIDs ?? topicSummary.updates.map(\.id)
            if shown == nil {
                topicUpdateIDs += (record?.heldLocalUpdateIDs ?? []).filter { !topicUpdateIDs.contains($0) }
            }

            var heldItems: [PublishHeldUpdateItem] = []
            var hasUnrecorded = false

            for updateID in topicUpdateIDs {
                if released.contains(updateID) { continue }
                let update = updatesByID[updateID]
                let reason: String
                if update?.localOnly == true {
                    reason = "Marked local only when saved."
                } else if heldSet.contains(updateID) {
                    if record?.holdReason == .unauthorized {
                        reason = "Saved without a confirmed authorization."
                    } else if record?.holdReason == .decisionUnrecorded {
                        reason = "Saved before its sync decision was recorded."
                        hasUnrecorded = true
                    } else {
                        reason = "Held back from automatic sync."
                    }
                } else if record == nil || (!eligibleSet.contains(updateID) && record?.syncedUpdateID != updateID) {
                    hasUnrecorded = true
                    reason = "Saved here without a recorded sync decision."
                } else {
                    continue
                }
                let title = (update?.title ?? linesByID[updateID]?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                heldItems.append(PublishHeldUpdateItem(
                    id: updateID,
                    title: title.isEmpty ? "Untitled update" : title,
                    summary: update?.summary ?? linesByID[updateID]?.summary ?? "Saved update",
                    judgement: PublishResearchPresentation.updateJudgement(for: update),
                    claims: PublishResearchPresentation.claimItems(for: update),
                    figureCount: update?.figures.count ?? 0,
                    reason: reason,
                    sections: update.map(PublishHeldUpdatePreview.sections(of:)) ?? [],
                    figures: update.map { PublishHeldUpdatePreview.figures(of: $0, folder: service?.updateFolder(topicID: $0.topicID, updateID: $0.id)) } ?? []
                ))
            }

            let effectiveState: ResearchSyncState
            let effectiveReason: String?
            if let record {
                if hasUnrecorded && record.syncState != .savedHere {
                    effectiveState = .savedHere
                    effectiveReason = "Contains an update saved without a recorded sync decision. Review and release it here before syncing."
                } else {
                    (effectiveState, effectiveReason) = PublishResearchPresentation.stateForTarget(of: record, target: currentTarget)
                }
            } else {
                effectiveState = .savedHere
                effectiveReason = "Saved in this Library without any sync record. Review and release it here to sync."
            }

            let resolvedReadableStatus = PublishResearchPresentation.resolvedPageReadableStatus(for: record, target: currentTarget)
            let isCurrent = PublishResearchPresentation.isCurrent(record, target: currentTarget)
            rows.append(PublishResearchTopicRow(
                id: topicSummary.id,
                title: topicSummary.title,
                syncState: effectiveState,
                pageReadableVerified: isCurrent && record?.pageReadableVerified == true,
                pageReadableStatus: resolvedReadableStatus,
                statusReason: [readError, effectiveReason].compactMap { $0 }.joined(separator: " "),
                lastAttemptAt: record?.lastAttemptAt,
                syncedAt: isCurrent ? record?.syncedAt : nil,
                topicLink: isCurrent ? record?.topicLink : nil,
                updateLink: isCurrent ? record?.updateLink : nil,
                heldUpdates: heldItems,
                question: topicSummary.question,
                readError: readError
            ))
        }

        // Also surface sync records for this Library whose topic wasn't listed from disk.
        for record in syncRecords.values where !seenIDs.contains(record.topicID) {
            if let libraryID, !libraryID.isEmpty, !record.libraryID.isEmpty, record.libraryID != libraryID {
                continue
            }
            let heldItems = record.heldLocalUpdateIDs.map { id in
                PublishHeldUpdateItem(
                    id: id,
                    title: "Saved update",
                    summary: "Saved update",
                    judgement: "Not available",
                    claims: [],
                    figureCount: 0,
                    reason: PublishResearchPresentation.holdReasonText(record.holdReason)
                )
            }
            let resolvedReadableStatus = PublishResearchPresentation.resolvedPageReadableStatus(for: record, target: currentTarget)
            let isCurrent = PublishResearchPresentation.isCurrent(record, target: currentTarget)
            let (state, stateReason) = PublishResearchPresentation.stateForTarget(of: record, target: currentTarget)
            let readError = PublishResearchPresentation.unreadableTopicText(nil)
            rows.append(PublishResearchTopicRow(
                id: record.topicID,
                title: record.topicID,
                syncState: state,
                pageReadableVerified: isCurrent && record.pageReadableVerified,
                pageReadableStatus: resolvedReadableStatus,
                statusReason: [readError, stateReason].compactMap { $0 }.joined(separator: " "),
                lastAttemptAt: record.lastAttemptAt,
                syncedAt: isCurrent ? record.syncedAt : nil,
                topicLink: isCurrent ? record.topicLink : nil,
                updateLink: isCurrent ? record.updateLink : nil,
                heldUpdates: heldItems,
                readError: readError
            ))
        }

        snapshot.rows = rows.sorted {
            let lhs = $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle)
            return lhs == .orderedSame ? $0.id < $1.id : lhs == .orderedAscending
        }
        return snapshot
    }
}

/// Plain-language presentation helpers for the Publish page (`specs/04_UI_RULES.md`).
enum PublishResearchPresentation {
    static func stateLabel(for state: ResearchSyncState) -> String {
        switch state {
        case .savedHere: return "Saved here"
        case .syncPending: return "Sync pending"
        case .pushed: return "Pushed"
        case .onlineDataMatches: return "Online data matches"
        case .pageReadable: return "Page readable"
        }
    }

    static func stateIcon(for state: ResearchSyncState) -> String {
        switch state {
        case .savedHere: return "tray.and.arrow.down"
        case .syncPending: return "clock"
        case .pushed: return "arrow.up.circle"
        case .onlineDataMatches: return "checkmark.circle"
        case .pageReadable: return "doc.text.magnifyingglass"
        }
    }

    static func topicsDescription(allTopics: Bool, topicIDs: [String], rows: [PublishResearchTopicRow] = []) -> String {
        if allTopics {
            return "All topics in this Library"
        }
        if topicIDs.isEmpty {
            return "None"
        }
        let titlesByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.displayTitle) })
        return topicIDs.map { titlesByID[$0] ?? $0 }.joined(separator: ", ")
    }

    static func holdReasonText(_ reason: ResearchSyncHoldReason?) -> String {
        switch reason {
        case .localOnly: return "Marked local only when saved."
        case .heldBack: return "Held back from automatic sync."
        case .unauthorized: return "Saved without a confirmed authorization."
        case .decisionUnrecorded: return "Saved without a recorded sync decision."
        case nil: return "Kept on this Mac."
        }
    }

    static func unreadableTopicText(_ error: Error?) -> String {
        let detail = error.map { " (\($0.localizedDescription))" } ?? ""
        return "The updates of this topic could not be read\(detail). Held-back updates cannot be reviewed or released until it can be read."
    }

    /// Whether the record's verification is about the target that is authorized now (#742).
    static func isCurrent(_ record: ResearchTopicSyncRecord?, target: ResearchSyncTarget?) -> Bool {
        guard let recorded = record?.target, let target else { return false }
        return recorded == target
    }

    /// The state to show for `target`. What was sent to or verified on another target is named as history only.
    static func stateForTarget(
        of record: ResearchTopicSyncRecord, target: ResearchSyncTarget?
    ) -> (state: ResearchSyncState, reason: String?) {
        guard [.pushed, .onlineDataMatches, .pageReadable].contains(record.syncState), !isCurrent(record, target: target) else {
            return (record.syncState, record.lastError)
        }
        let now = target.map { "Not verified for the current target \($0.site) (\($0.remote), \($0.branch)). Retry to sync and check it there." }
            ?? "No confirmed authorization is active, so nothing is verified for a current target."
        guard let old = record.target else {
            return (.savedHere, "\(now) An earlier check did not record where it was made.")
        }
        let verb = record.syncState == .pushed ? "Earlier pushed to" : "Earlier verified on"
        let when = displayTimestamp(record.syncedAt ?? record.lastAttemptAt).map { " at \($0)" } ?? ""
        return (.savedHere, "\(now) \(verb) \(old.site) (\(old.remote), \(old.branch))\(when).")
    }

    static func resolvedPageReadableStatus(for record: ResearchTopicSyncRecord?, target: ResearchSyncTarget?) -> String {
        guard let record, isCurrent(record, target: target) else { return "notVerified" }
        if record.pageReadableVerified || record.syncState == .pageReadable {
            return "readable"
        }
        if let status = record.pageReadableStatus, !status.isEmpty {
            return status
        }
        return "notVerified"
    }

    static func pageReadableText(for status: String, verified: Bool) -> String {
        if verified || status == "readable" {
            return "Page readable: verified."
        }
        if status == "notReadable" {
            return "Page readable: not readable."
        }
        return "Page readable: not verified."
    }

    static func claimStateLabel(for state: ResearchClaimState) -> String {
        switch state {
        case .supported: return "Supported"
        case .uncertain: return "Uncertain"
        case .conflicting: return "Conflicting"
        case .withdrawn: return "Withdrawn"
        }
    }

    static func claimItems(for update: ResearchUpdate?) -> [PublishHeldClaimItem] {
        guard let update else { return [] }
        return update.claims.map { claim in
            PublishHeldClaimItem(
                id: claim.id,
                text: claim.text,
                stateLabel: claimStateLabel(for: claim.state)
            )
        }
    }

    static func updateJudgement(for update: ResearchUpdate?) -> String {
        guard let update else { return "Not available" }
        let kindText: String
        switch update.kind {
        case .newMeasurement: kindText = "New measurement"
        case .recomputation: kindText = "Recomputation"
        case .correction: kindText = "Correction"
        }
        guard !update.claims.isEmpty else { return kindText }
        let supported = update.claims.filter { $0.state == .supported }.count
        let uncertain = update.claims.filter { $0.state == .uncertain }.count
        let conflicting = update.claims.filter { $0.state == .conflicting }.count
        let withdrawn = update.claims.filter { $0.state == .withdrawn }.count
        var parts: [String] = []
        if supported > 0 { parts.append("\(supported) supported") }
        if uncertain > 0 { parts.append("\(uncertain) uncertain") }
        if conflicting > 0 { parts.append("\(conflicting) conflicting") }
        if withdrawn > 0 { parts.append("\(withdrawn) withdrawn") }
        let detail = parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
        let noun = update.claims.count == 1 ? "claim" : "claims"
        return "\(kindText) · \(update.claims.count) \(noun)\(detail)"
    }

    /// Formats an ISO-8601 timestamp as `MM-DD HH:mm` for the current year, or `YYYY-MM-DD HH:mm` for another year.
    static func displayTimestamp(_ isoString: String?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let raw = isoString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = parser.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.dateFormat = sameYear ? "MM-dd HH:mm" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
