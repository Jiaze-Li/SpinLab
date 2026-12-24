import Foundation
import SpinLabCore

// MARK: - Store

extension LibraryStore {
    static let growthSchemaKey = "growthSchemaVersion"
    static let growthsKey = "growths"
    private static let legacyGrowthKeys = ["numericTags", "numericDisplay"]

    /// Reads the Growth section of a Batch. A V1 Library or a Batch that has not adopted the contract
    /// reads as empty.
    func loadGrowthRecord(batchID: String, rootURL: URL) throws -> GrowthBatchRecord {
        let layout = resolveLayout(at: rootURL)
        if case let .invalid(error) = layout { throw error }
        guard layout.isV2 else { return GrowthBatchRecord(schemaVersion: nil, growths: []) }
        return try readingBatch(batchID) {
            try parseGrowthRecord(from: try batchRecords.fields(in: v2BatchDirectoryURL(rootURL, batchID: batchID)), batchID: batchID)
        }
    }

    /// Resolves each participant of a Growth. A permanently deleted Sample stays as a tombstone UID.
    func growthParticipantStates(of growth: LibraryGrowth, batchID: String, rootURL: URL) -> [String: GrowthParticipantState] {
        var states: [String: GrowthParticipantState] = [:]
        for uid in growth.sampleUIDs {
            let folder = v2SampleDirectoryURL(rootURL, sampleUID: uid)
            guard sampleRecords.exists(in: folder) else { states[uid] = .deleted; continue }
            if let sample = sampleRecords.listed(in: folder) {
                states[uid] = sample.deletedAt == nil ? .live : .trashed
            } else {
                states[uid] = .trashed   // unreadable: never presented as operable
            }
        }
        return states
    }

    @discardableResult
    func commitGrowthAppend(_ submission: GrowthAppendSubmission, rootURL: URL, rules: GrowthRules = .builtin, now: Date = Date(),
                            batchChanged: (BatchRecordChange) -> Void = { _ in }) throws -> GrowthCommitReceipt {
        let (receipt, change) = try changeGrowths(batchID: submission.batchID, rootURL: rootURL) {
            try append(submission, to: &$0, rootURL: rootURL, rules: rules, now: now)
        }
        batchChanged(change)
        return receipt
    }

    /// What `commitGrowthAppend` would do now, with the same checks. Writes nothing.
    func checkGrowthAppend(_ submission: GrowthAppendSubmission, rootURL: URL, rules: GrowthRules) throws -> GrowthCommitReceipt {
        var record = try loadGrowthRecord(batchID: submission.batchID, rootURL: rootURL)
        return try append(submission, to: &record, rootURL: rootURL, rules: rules, now: Date())
    }

    private func append(_ submission: GrowthAppendSubmission, to record: inout GrowthBatchRecord, rootURL: URL, rules: GrowthRules, now: Date) throws -> GrowthCommitReceipt {
        // Stored times have one-second precision; keep memory and disk identical.
        let now = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        let growthID = Self.deterministicGrowthID(batchID: submission.batchID, operationID: submission.operationID)
        let creation = GrowthOperationRecord(id: submission.operationID, digest: submission.digest)
        // Replay: same operation already applied. Nothing is written again.
        if let index = record.growths.firstIndex(where: { $0.id == growthID }) {
            guard record.growths[index].creation == creation else { throw GrowthCommitError.operationConflict(submission.operationID) }
            return GrowthCommitReceipt(growth: record.growths[index], fingerprint: record.growths[index].fingerprint, index: index, replayed: true)
        }
        try validateParticipants(submission.sampleUIDs, batchID: submission.batchID, rootURL: rootURL, requireOperable: submission.sampleUIDs)
        try submission.orderCheck.verify(growths: record.growths, targets: submission.sampleUIDs)
        let normalized = GrowthNormalizer.normalize(
            fields: submission.fields, growthTypeID: submission.growthTypeID, origin: submission.origin, rules: rules,
            enforceRequired: !submission.origin.isHistorical
        )
        guard normalized.isValid else { throw GrowthCommitError.validation(normalized.issues) }
        let growth = LibraryGrowth(
            id: growthID, growthTypeId: submission.growthTypeID, occurredOn: normalized.occurredOn, sampleUIDs: submission.sampleUIDs,
            parameters: normalized.parameters,
            provenance: normalized.provenance.merging(submission.provenance.filter { normalized.provenance[$0.key] != nil }) { $1 },
            pending: normalized.pending, rulesVersion: rules.version, creation: creation, recordedAt: now, updatedAt: now
        )
        record.growths.append(growth)
        return GrowthCommitReceipt(growth: growth, fingerprint: growth.fingerprint, index: record.growths.count - 1, replayed: false)
    }

    @discardableResult
    func commitGrowthEdit(_ edit: GrowthEditSubmission, rootURL: URL, rules: GrowthRules = .builtin, now: Date = Date()) throws -> GrowthCommitReceipt {
        // Stored times have one-second precision; keep memory and disk identical.
        let now = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))

        return try changeGrowths(batchID: edit.batchID, rootURL: rootURL) { record in
            guard let index = record.growths.firstIndex(where: { $0.id == edit.growthID }) else {
                throw GrowthCommitError.growthNotFound(edit.growthID)
            }
            let current = record.growths[index]
            let digest = edit.digest

            if let applied = current.appliedEdits.first(where: { $0.id == edit.operationID }) {
                guard applied.digest == digest else { throw GrowthCommitError.operationConflict(edit.operationID) }
                return GrowthCommitReceipt(growth: current, fingerprint: current.fingerprint, index: index, replayed: true)
            }
            guard edit.basedOnFingerprint == current.fingerprint else {
                throw GrowthCommitError.staleEdit(currentFingerprint: current.fingerprint)
            }

            let added = edit.sampleUIDs.filter { !current.sampleUIDs.contains($0) }
            let removed = current.sampleUIDs.filter { !edit.sampleUIDs.contains($0) }
            let participantsChanged = !added.isEmpty || !removed.isEmpty || edit.sampleUIDs != current.sampleUIDs
            if participantsChanged && (!added.isEmpty || !removed.isEmpty) && !edit.confirmedParticipantChange {
                throw GrowthCommitError.participantChangeNeedsConfirmation(added: added, removed: removed)
            }
            // Only the Samples being added must be operable; Samples that already took part are kept as they are.
            try validateParticipants(edit.sampleUIDs, batchID: edit.batchID, rootURL: rootURL, requireOperable: added)
            if participantsChanged {
                let anyLive = edit.sampleUIDs.contains { uid in
                    let sample = try? sampleRecords.read(in: v2SampleDirectoryURL(rootURL, sampleUID: uid))
                    return sample.map { $0.deletedAt == nil && $0.batchId == edit.batchID } ?? false
                }
                guard anyLive else { throw GrowthCommitError.noLiveParticipantRemains }
            }

            let normalized = GrowthNormalizer.normalize(
                fields: edit.fields, growthTypeID: edit.growthTypeID, origin: edit.origin, rules: rules,
                enforceRequired: false, allowedExtraTagIDs: Set(current.parameters.keys)
            )
            guard normalized.isValid else { throw GrowthCommitError.validation(normalized.issues) }

            var updated = current
            updated.growthTypeId = edit.growthTypeID
            updated.occurredOn = normalized.occurredOn
            updated.sampleUIDs = edit.sampleUIDs
            updated.parameters = normalized.parameters
            updated.provenance = normalized.provenance
            updated.pending = normalized.pending
            updated.rulesVersion = rules.version
            updated.appliedEdits.append(GrowthOperationRecord(id: edit.operationID, digest: digest))
            updated.updatedAt = now

            record.growths[index] = updated
            return GrowthCommitReceipt(growth: updated, fingerprint: updated.fingerprint, index: index, replayed: false)
        }.result
    }

    // MARK: Validation

    private func validateParticipants(_ uids: [String], batchID: String, rootURL: URL, requireOperable: [String]) throws {
        guard !uids.isEmpty else { throw GrowthCommitError.noParticipants }
        var seen = Set<String>()
        var duplicates: [String] = []
        for uid in uids where !seen.insert(uid).inserted { duplicates.append(uid) }
        guard duplicates.isEmpty else { throw GrowthCommitError.duplicateSampleUIDs(Array(Set(duplicates)).sorted()) }
        for uid in requireOperable {
            let folder = v2SampleDirectoryURL(rootURL, sampleUID: uid)
            guard sampleRecords.exists(in: folder) else { throw GrowthCommitError.sampleNotFound(uid) }
            guard let sample = try? sampleRecords.read(in: folder) else { throw GrowthCommitError.sampleUnreadable(uid) }
            guard sample.batchId == batchID else { throw GrowthCommitError.sampleNotInBatch(sampleUID: uid, batchID: batchID) }
            guard sample.deletedAt == nil else { throw GrowthCommitError.sampleTrashed(uid) }
        }
    }

    static func deterministicGrowthID(batchID: String, operationID: String) -> String {
        "grw_" + String(GrowthDigest.hex("growth|\(batchID)|\(operationID)").prefix(24))
    }

    // MARK: Disk access (all Growth writes go through here)

    /// The only way to change Growths: `change` edits them as they are on disk now.
    private func changeGrowths<T>(batchID: String, rootURL: URL, _ change: (inout GrowthBatchRecord) throws -> T) throws -> (result: T, change: BatchRecordChange) {
        let layout = resolveLayout(at: rootURL)
        if case let .invalid(error) = layout { throw error }
        guard layout.isV2 else { throw GrowthCommitError.requiresV2Library }
        return try readingBatch(batchID) {
            try batchRecords.changeFields(in: v2BatchDirectoryURL(rootURL, batchID: batchID)) { fields in
                var record = try parseGrowthRecord(from: fields, batchID: batchID)
                let before = record.growths
                let result = try change(&record)
                if record.growths != before {
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    fields[Self.growthsKey] = try JSONSerialization.jsonObject(with: try encoder.encode(record.growths))
                    fields[Self.growthSchemaKey] = GrowthBatchRecord.supportedSchemaVersion
                }
                return result
            }
        }
    }

    /// Takes back one Growth of a failed creation from a Batch that others have changed since.
    func removeGrowthOfFailedCreation(_ growthID: String, batchID: String, rootURL: URL) throws {
        _ = try changeGrowths(batchID: batchID, rootURL: rootURL) { $0.growths.removeAll { $0.id == growthID } }
    }

    private func readingBatch<T>(_ batchID: String, _ body: () throws -> T) throws -> T {
        do { return try body() } catch let error as BatchRecordError {
            if case .missing = error { throw GrowthCommitError.batchNotFound(batchID) }
            throw GrowthCommitError.batchUnreadable(batchID)
        }
    }

    private func parseGrowthRecord(from object: [String: Any], batchID: String) throws -> GrowthBatchRecord {
        let schema = object[Self.growthSchemaKey] as? Int
        if let schema, schema > GrowthBatchRecord.supportedSchemaVersion {
            throw GrowthCommitError.unsupportedGrowthSchema(found: schema, supported: GrowthBatchRecord.supportedSchemaVersion)
        }
        guard let rawGrowths = object[Self.growthsKey] else { return GrowthBatchRecord(schemaVersion: schema, growths: []) }
        // Growths without the contract marker, or undecodable Growths, are never overwritten.
        guard schema != nil, JSONSerialization.isValidJSONObject(rawGrowths),
              let data = try? JSONSerialization.data(withJSONObject: rawGrowths) else {
            throw GrowthCommitError.batchUnreadable(batchID)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let growths = try? decoder.decode([LibraryGrowth].self, from: data) else { throw GrowthCommitError.batchUnreadable(batchID) }
        return GrowthBatchRecord(schemaVersion: schema, growths: growths)
    }

    // MARK: Legacy write protection

    /// Once a Batch has adopted the Growth contract, the old Batch-level growth numbers can no longer be written.
    static func refuseBatchLevelGrowth(_ payload: [String: Any], over existing: [String: Any], batchID: String) throws {
        guard existing[growthSchemaKey] != nil else { return }
        for key in legacyGrowthKeys {
            let old = existing[key] as? [String: Any] ?? [:]
            let new = payload[key] as? [String: Any] ?? [:]
            if !NSDictionary(dictionary: old).isEqual(to: new) {
                throw LibraryDrawerError.growthContractBatchRejectsLegacyWrite(batchId: batchID)
            }
        }
    }
}
