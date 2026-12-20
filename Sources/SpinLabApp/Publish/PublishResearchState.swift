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

    var canRelease: Bool {
        !heldUpdates.isEmpty
    }

    var isFailure: Bool {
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
        fileManager: FileManager = .default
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
            let shown = try? service?.show(topicID: topicSummary.id)
            let topicUpdateIDs = shown?.topic.updateIDs ?? []
            let updatesByID = Dictionary(uniqueKeysWithValues: (shown?.updates ?? []).map { ($0.id, $0) })
            let released = record?.releasedUpdateIDSet ?? []
            let heldSet = Set(record?.heldLocalUpdateIDs ?? [])
            let eligibleSet = Set(record?.eligibleUpdateIDs ?? [])

            var heldItems: [PublishHeldUpdateItem] = []
            var hasUnrecorded = false

            for updateID in topicUpdateIDs {
                if released.contains(updateID) { continue }
                let update = updatesByID[updateID]
                let updateTitle = (update?.title.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled update"
                let summary = update?.summary ?? "Saved update"
                let judgement = PublishResearchPresentation.updateJudgement(for: update)
                let claims = PublishResearchPresentation.claimItems(for: update)
                let figureCount = update?.figures.count ?? 0
                if update?.localOnly == true {
                    heldItems.append(PublishHeldUpdateItem(
                        id: updateID,
                        title: updateTitle,
                        summary: summary,
                        judgement: judgement,
                        claims: claims,
                        figureCount: figureCount,
                        reason: "Marked local only when saved."
                    ))
                } else if heldSet.contains(updateID) {
                    let reason: String
                    if record?.holdReason == .unauthorized {
                        reason = "Saved without a confirmed authorization."
                    } else if record?.holdReason == .decisionUnrecorded {
                        reason = "Saved before its sync decision was recorded."
                        hasUnrecorded = true
                    } else {
                        reason = "Held back from automatic sync."
                    }
                    heldItems.append(PublishHeldUpdateItem(
                        id: updateID,
                        title: updateTitle,
                        summary: summary,
                        judgement: judgement,
                        claims: claims,
                        figureCount: figureCount,
                        reason: reason
                    ))
                } else if record == nil || (!eligibleSet.contains(updateID) && record?.syncedUpdateID != updateID) {
                    hasUnrecorded = true
                    heldItems.append(PublishHeldUpdateItem(
                        id: updateID,
                        title: updateTitle,
                        summary: summary,
                        judgement: judgement,
                        claims: claims,
                        figureCount: figureCount,
                        reason: "Saved here without a recorded sync decision."
                    ))
                }
            }

            let effectiveState: ResearchSyncState
            let effectiveReason: String?
            if let record {
                if hasUnrecorded && record.syncState != .savedHere {
                    effectiveState = .savedHere
                    effectiveReason = "Contains an update saved without a recorded sync decision. Review and release it here before syncing."
                } else {
                    effectiveState = record.syncState
                    effectiveReason = record.lastError
                }
            } else {
                effectiveState = .savedHere
                effectiveReason = "Saved in this Library without any sync record. Review and release it here to sync."
            }

            let resolvedReadableStatus = PublishResearchPresentation.resolvedPageReadableStatus(for: record)
            rows.append(PublishResearchTopicRow(
                id: topicSummary.id,
                title: topicSummary.title,
                syncState: effectiveState,
                pageReadableVerified: record?.pageReadableVerified ?? false,
                pageReadableStatus: resolvedReadableStatus,
                statusReason: effectiveReason,
                lastAttemptAt: record?.lastAttemptAt,
                syncedAt: record?.syncedAt,
                topicLink: record?.topicLink,
                updateLink: record?.updateLink,
                heldUpdates: heldItems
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
            let resolvedReadableStatus = PublishResearchPresentation.resolvedPageReadableStatus(for: record)
            rows.append(PublishResearchTopicRow(
                id: record.topicID,
                title: record.topicID,
                syncState: record.syncState,
                pageReadableVerified: record.pageReadableVerified,
                pageReadableStatus: resolvedReadableStatus,
                statusReason: record.lastError,
                lastAttemptAt: record.lastAttemptAt,
                syncedAt: record.syncedAt,
                topicLink: record.topicLink,
                updateLink: record.updateLink,
                heldUpdates: heldItems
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

    static func resolvedPageReadableStatus(for record: ResearchTopicSyncRecord?) -> String {
        guard let record else { return "notVerified" }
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
