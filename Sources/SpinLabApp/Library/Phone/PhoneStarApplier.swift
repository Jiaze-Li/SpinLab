import Foundation

/// Stores the star the researcher gave a Sample on the website (`starSet`) in its `sample.json`. The last one wins:
/// a star has no earlier value worth asking about.
struct PhoneStarApplier {
    static let kind = "starSet"

    var rootURL: URL
    var store: LibraryStore

    func apply(_ op: PhonePendingOperation, now: Date = Date()) -> PhoneOpOutcome {
        guard let envelope = op.envelope, case let .bool(starred)? = envelope.payload["starred"] else {
            return .rejected(reasonCode: "invalid_payload", message: "A star needs starred: true or false.")
        }
        guard let uid = envelope.target?["sample_uid"]?.stringValue, SampleIdentityRule.isValidUID(uid) else {
            return .rejected(reasonCode: "invalid_target", message: "Missing or invalid target sample_uid.")
        }
        let folder = store.v2SampleDirectoryURL(rootURL, sampleUID: uid)
        guard store.resolveLayout(at: rootURL).isV2, store.sampleRecords.exists(in: folder) else {
            return .rejected(reasonCode: "target_not_found", message: "Sample '\(uid)' was not found in this Library.")
        }
        var refused: PhoneOpOutcome?
        do {
            try store.sampleRecords.change(in: folder) { disk in
                if let recorded = disk.appliedPhoneOps?.first(where: { $0.operationId == op.operationId }) {
                    if recorded.operationHash != op.operationHash {
                        refused = .rejected(reasonCode: "operation_id_hash_mismatch", message: "Operation ID was already applied with a different hash.")
                    }
                    return
                }
                guard disk.deletedAt == nil else {
                    refused = .rejected(reasonCode: "sample_in_trash", message: "Sample '\(disk.displayName)' is in the Trash.")
                    return
                }
                disk.starred = starred ? true : nil
                disk.updatedAt = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
                disk.appliedPhoneOps = (disk.appliedPhoneOps ?? []) + [AppliedPhoneOperation(
                    operationId: op.operationId, operationHash: op.operationHash, kind: op.kind, appliedAt: now, cloudAckedAt: nil
                )]
            }
        } catch {
            return .failed("Star not saved: \(error.localizedDescription)")
        }
        return refused ?? .applied(afterAck: { [store] in
            try store.sampleRecords.change(in: folder) { $0.markPhoneOpCloudAcked(op.operationId, at: Date()) }
        })
    }
}
