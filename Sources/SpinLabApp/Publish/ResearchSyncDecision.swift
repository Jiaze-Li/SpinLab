import Foundation
import SpinLabCore

/// Structured reason why a saved research update stays local instead of syncing (#710, #716).
/// Callers branch on this value rather than matching words inside human-facing messages.
enum ResearchSyncHoldReason: String, Codable, Equatable, Sendable {
    case localOnly
    case heldBack
    case unauthorized
    case decisionUnrecorded
}

/// Shared answer formatting and recording helper for post-save research sync decisions (#716).
enum ResearchSyncDecision {
    static func unrecordedNote(detail: String? = nil) -> String {
        if let detail, !detail.isEmpty {
            return "The update is saved, but its sync decision could not be recorded (\(detail)). Nothing left this machine."
        }
        return "The update is saved, but its sync decision could not be recorded. Nothing left this machine."
    }

    static func redactedError(_ error: Error, knownPaths: [String?]) -> String {
        ResearchTopicPublisher.redactErrorText(error.localizedDescription, knownPaths: knownPaths.compactMap { $0 })
    }

    static func unrecordedPublishResult(
        topicID: String,
        updateID: String?,
        detail: String? = nil
    ) -> ResearchPublishResult {
        .init(
            state: "localOnly",
            topicID: topicID,
            updateID: updateID,
            reason: unrecordedNote(detail: detail),
            syncState: .savedHere,
            pageReadable: "notVerified",
            holdReason: .decisionUnrecorded
        )
    }

    static func applyUnrecorded(
        to result: inout ResearchSaveResult,
        detail: String? = nil,
        preserveExistingNote: Bool = false
    ) {
        result.syncState = ResearchSyncState.savedHere.rawValue
        result.syncHoldReason = ResearchSyncHoldReason.decisionUnrecorded.rawValue
        if !preserveExistingNote || result.syncNote == nil {
            result.syncNote = unrecordedNote(detail: detail)
        }
    }

    static func pendingNote(topicID: String, backgroundActive: Bool) -> String {
        backgroundActive
            ? "Sync is pending and will be picked up automatically."
            : "Sync is pending (no background collector is running; run `topics publish --topic \(topicID)` or open SpinLab to finish)."
    }

    /// Applies the outcome of `ResearchTopicSyncCoordinator.afterSave` (or a failure to record it)
    /// to `result`, using structured `syncHoldReason` and redacted error details.
    @discardableResult
    static func recordAfterSave(
        into result: inout ResearchSaveResult,
        draft: ResearchDraft,
        service: ResearchTopicService,
        scopeStore: ResearchPublishScopeStore,
        syncStore: ResearchTopicSyncStore,
        webRepo: URL?,
        isolation: IsolatedLaunch.Configuration?,
        backgroundActive: Bool
    ) -> ResearchTopicSyncRecord? {
        guard ["saved", "alreadyStored"].contains(result.state) else { return nil }
        do {
            guard let record = try ResearchTopicSyncCoordinator.afterSave(
                saveResult: result,
                draft: draft,
                service: service,
                scopeStore: scopeStore,
                syncStore: syncStore,
                webRepo: webRepo,
                isolation: isolation
            ) else { return nil }
            result.syncState = record.syncState.rawValue
            if record.syncState == .syncPending, let topicID = result.topicID {
                result.syncNote = pendingNote(topicID: topicID, backgroundActive: backgroundActive)
                result.syncHoldReason = nil
            } else if record.syncState == .savedHere {
                result.syncNote = record.lastError
                result.syncHoldReason = record.holdReason?.rawValue
            } else {
                result.syncHoldReason = nil
            }
            return record
        } catch {
            let detail = redactedError(error, knownPaths: [
                service.rootURL.path,
                webRepo?.path,
                syncStore.directory.path,
                scopeStore.workDirectory.path
            ])
            applyUnrecorded(to: &result, detail: detail)
            return nil
        }
    }

    /// Reads the sync decision recorded by the open app for the current `updateID`, failing closed
    /// with `decisionUnrecorded` if missing, mismatched, or unreadable.
    static func applyAppRecordedDecision(
        into result: inout ResearchSaveResult,
        syncStore: ResearchTopicSyncStore,
        knownPaths: [String?]
    ) {
        guard ["saved", "alreadyStored"].contains(result.state), let topicID = result.topicID else { return }
        do {
            if let record = try syncStore.record(for: topicID),
               let updateID = result.updateID,
               record.latestUpdateID == updateID {
                result.syncState = record.syncState.rawValue
                if record.syncState == .savedHere {
                    result.syncNote = record.lastError
                    result.syncHoldReason = record.holdReason?.rawValue
                }
            } else {
                applyUnrecorded(to: &result, preserveExistingNote: true)
            }
        } catch {
            let detail = redactedError(error, knownPaths: knownPaths + [syncStore.directory.path])
            applyUnrecorded(to: &result, detail: detail, preserveExistingNote: true)
        }
    }
}
