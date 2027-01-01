import Foundation
import SpinLabCore
import SpinLabDomain

/// Writes the edit-confirm audit events of a pending item (specs/01, Audit and traceability):
/// the user saving or reverting a draft, and confirming it with Apply. Archive-apply events are
/// written by `InboxArchiveApplyService`; both go to the same log.
struct InboxDraftAuditRecorder {
    enum Action: String {
        case save = "save_draft"
        case revert = "revert_draft"
        case confirm = "confirm_draft"

        var result: String {
            switch self {
            case .save: return "saved"
            case .revert: return "reverted"
            case .confirm: return "confirmed"
            }
        }
    }

    /// Timestamp format of every Inbox audit event, edit-confirm and apply alike.
    static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    let auditLogger: any AuditLogging

    /// `targets` are the Samples the draft points at.
    /// Without an initialized, unblocked Library the event goes to the App Support log only.
    func record(
        _ action: Action,
        pending: SpinLabDomain.PendingImport,
        draft: PendingImportConfirmationDraft?,
        routingDraft: PendingRoutingDraft?,
        targets: [String],
        libraryRootURL: URL?
    ) {
        let event = AuditEvent(
            eventID: UUID().uuidString,
            timestamp: Self.timestampFormatter.string(from: Date()),
            action: action.rawValue,
            sourceFileName: pending.fileName,
            sourceFilePath: pending.sourceFilePath,
            targetDrawers: targets,
            result: action.result,
            metadata: Self.metadata(pendingID: pending.id, draft: draft, routingDraft: routingDraft)
        )
        let mirror = libraryRootURL.flatMap { root -> URL? in
            guard LibraryLayoutRouter.resolve(rootURL: root) == .v2,
                  LibraryOpenGuard.blockReason(rootURL: root) == nil else { return nil }
            return root
        }
        auditLogger.logImportEvent(event, libraryRootURL: mirror)
    }

    /// The Samples a draft points at: its explicit targets or the routing suggestions before selection.
    static func targets(draft: PendingImportConfirmationDraft?, routeTargets: [SpinLabDomain.RouteTarget]) -> [String] {
        let v2TargetUIDs = draft?.v2Targets.map(\.sampleUID) ?? []
        return v2TargetUIDs.isEmpty ? routeTargets.map(\.sampleId) : v2TargetUIDs
    }

    private static func metadata(
        pendingID: UUID,
        draft: PendingImportConfirmationDraft?,
        routingDraft: PendingRoutingDraft?
    ) -> [String: String] {
        var metadata = ["pendingID": pendingID.uuidString]
        if let draft {
            metadata["workflowID"] = draft.workflowID
            metadata["sampleName"] = draft.sampleName
            metadata["conditions"] = joined(draft.conditionValues)
            if !draft.v2Targets.isEmpty {
                metadata["v2Targets"] = draft.v2Targets.map(\.sampleUID).joined(separator: ", ")
            }
        } else {
            // Nothing was edited: the parsed values are what the user confirmed.
            metadata["draft"] = "parsed values"
        }
        if let routingDraft {
            metadata["fileSampleKey"] = routingDraft.fileSampleKey
            if !routingDraft.channelSampleKeyOverrides.isEmpty {
                metadata["channelSampleOverrides"] = joined(routingDraft.channelSampleKeyOverrides)
            }
        }
        return metadata
    }

    private static func joined(_ values: [String: String]) -> String {
        values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }
}
