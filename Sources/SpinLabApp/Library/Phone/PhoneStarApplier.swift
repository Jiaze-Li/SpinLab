import Foundation

/// Stores researcher-owned Sample flags (`starred`, `paused`, `needAngles`) submitted as `starSet` in `sample.json`.
/// Last write wins per flag; flags omitted from the payload stay as they are on disk.
struct PhoneStarApplier {
    static let kind = "starSet"
    static let allowedFlags: Set<String> = ["starred", "paused", "needAngles"]

    var rootURL: URL
    var store: LibraryStore

    func apply(_ op: PhonePendingOperation, now: Date = Date()) -> PhoneOpOutcome {
        guard let envelope = op.envelope, !envelope.payload.isEmpty else {
            return .rejected(reasonCode: "invalid_payload", message: "Sample flags need at least one of starred, paused, or needAngles.")
        }
        var updates: [String: Bool] = [:]
        for (key, value) in envelope.payload {
            guard Self.allowedFlags.contains(key), case let .bool(flag) = value else {
                return .rejected(reasonCode: "invalid_payload", message: "Sample flag '\(key)' must be one of starred, paused, or needAngles with a boolean value.")
            }
            updates[key] = flag
        }
        guard let uid = envelope.target?["sample_uid"]?.stringValue, SampleIdentityRule.isValidUID(uid) else {
            return .rejected(reasonCode: "invalid_target", message: "Missing or invalid target sample_uid.")
        }
        let folder = store.v2SampleDirectoryURL(rootURL, sampleUID: uid)
        guard store.resolveLayout(at: rootURL) == .v2, store.sampleRecords.exists(in: folder) else {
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
                if let value = updates["starred"] { disk.starred = value ? true : nil }
                if let value = updates["paused"] { disk.paused = value ? true : nil }
                if let value = updates["needAngles"] { disk.needAngles = value ? true : nil }
                disk.updatedAt = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
                disk.appliedPhoneOps = (disk.appliedPhoneOps ?? []) + [AppliedPhoneOperation(
                    operationId: op.operationId, operationHash: op.operationHash, kind: op.kind, appliedAt: now, cloudAckedAt: nil
                )]
            }
        } catch {
            return .failed("Sample flags not saved: \(error.localizedDescription)")
        }
        return refused ?? .applied(afterAck: { [store] in
            try store.sampleRecords.change(in: folder) { $0.markPhoneOpCloudAcked(op.operationId, at: Date()) }
        })
    }
}
