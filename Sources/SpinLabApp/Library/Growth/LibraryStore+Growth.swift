import Foundation
import SpinLabCore

// MARK: - Submissions and results

/// How an Add Layer request proves the order it was made against. A request that arrives after other
/// growths already involve its target Samples must not silently take "arrival order" as the real
/// growth order.
enum GrowthOrderCheck: Hashable, Sendable {
    /// The Batch's last Growth ID the submitter saw (nil = the Batch had no Growth).
    case observedTail(String?)
    /// The user has explicitly confirmed that this Growth happened after the later ones.
    case acknowledged
}

/// Appends one new Growth (New Sample's first growth, or Add Layer) to a Batch for existing Samples.
struct GrowthAppendSubmission: Sendable {
    var operationID: String
    var batchID: String
    var growthTypeID: String
    var fields: [GrowthRawField]
    var sampleUIDs: [String]
    var origin: GrowthInputOrigin
    var orderCheck: GrowthOrderCheck

    var digest: String {
        GrowthDigest.hex((["append", batchID, growthTypeID] + fields.map { "\($0.key)=\($0.value)" } + ["samples"] + sampleUIDs).joined(separator: "\n"))
    }
}

/// Corrects one existing Growth. `fields` is the complete edited input (not a patch).
struct GrowthEditSubmission: Sendable {
    var operationID: String
    var batchID: String
    var growthID: String
    /// Fingerprint of the Growth the editor started from.
    var basedOnFingerprint: String
    var growthTypeID: String
    var fields: [GrowthRawField]
    var sampleUIDs: [String]
    /// The user has seen and confirmed the added/removed Samples.
    var confirmedParticipantChange: Bool
    var origin: GrowthInputOrigin

    var digest: String {
        GrowthDigest.hex((["edit", batchID, growthID, basedOnFingerprint, growthTypeID] + fields.map { "\($0.key)=\($0.value)" }
                          + ["samples"] + sampleUIDs + [confirmedParticipantChange ? "confirmed" : "unconfirmed"]).joined(separator: "\n"))
    }
}

struct GrowthCommitReceipt: Equatable, Sendable {
    var growth: LibraryGrowth
    var fingerprint: String
    var index: Int
    /// True when this exact request had already been applied and nothing was written again.
    var replayed: Bool
}

enum GrowthParticipantState: Equatable, Sendable {
    case live
    case trashed
    /// The Sample no longer exists (permanently deleted). Its UID stays in the Growth as a tombstone.
    case deleted
}

enum GrowthCommitError: LocalizedError, Equatable {
    case requiresV2Library
    case batchNotFound(String)
    case batchUnreadable(String)
    case unsupportedGrowthSchema(found: Int, supported: Int)
    case growthNotFound(String)
    case noParticipants
    case duplicateSampleUIDs([String])
    case sampleNotFound(String)
    case sampleUnreadable(String)
    case sampleNotInBatch(sampleUID: String, batchID: String)
    case sampleTrashed(String)
    case validation([GrowthIssue])
    case operationConflict(String)
    case orderUncertain(laterGrowthIDs: [String])
    case unknownOrderBasis(String)
    case staleEdit(currentFingerprint: String)
    case participantChangeNeedsConfirmation(added: [String], removed: [String])
    case noLiveParticipantRemains

    var errorDescription: String? {
        switch self {
        case .requiresV2Library: return "Growth records are only available in a V2 Library."
        case .batchNotFound(let id): return "Batch '\(id)' was not found."
        case .batchUnreadable(let id): return "Batch '\(id)' could not be read; nothing was changed."
        case let .unsupportedGrowthSchema(found, supported): return "This Batch uses Growth schema \(found); this app supports up to \(supported)."
        case .growthNotFound(let id): return "Growth '\(id)' was not found."
        case .noParticipants: return "Select at least one Sample."
        case .duplicateSampleUIDs(let uids): return "Samples were selected more than once: \(uids.joined(separator: ", "))."
        case .sampleNotFound(let uid): return "Sample '\(uid)' does not exist."
        case .sampleUnreadable(let uid): return "Sample '\(uid)' could not be read."
        case let .sampleNotInBatch(uid, batch): return "Sample '\(uid)' does not belong to Batch '\(batch)'."
        case .sampleTrashed(let uid): return "Sample '\(uid)' is in Trash and cannot be used."
        case .validation(let issues): return issues.map { $0.errorDescription ?? $0.detail }.joined(separator: "\n")
        case .operationConflict(let id): return "Operation '\(id)' was already used for a different request."
        case .orderUncertain(let later): return "Later growths already involve these Samples (\(later.joined(separator: ", "))); confirm the real order first."
        case .unknownOrderBasis(let id): return "The Growth '\(id)' the request was based on no longer exists."
        case .staleEdit: return "This Growth was changed after you started editing. Review the current values and try again."
        case .participantChangeNeedsConfirmation: return "Changing the participating Samples needs confirmation."
        case .noLiveParticipantRemains: return "A Growth must keep at least one active Sample."
        }
    }
}

private enum GrowthCommitLock {
    static let lock = NSLock()
}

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
        let url = v2BatchDirectoryURL(rootURL, batchID: batchID).appending(path: "batch.json")
        return try parseGrowthRecord(from: try readBatchObject(at: url, batchID: batchID), batchID: batchID)
    }

    /// Resolves each participant of a Growth. A permanently deleted Sample stays as a tombstone UID.
    func growthParticipantStates(of growth: LibraryGrowth, batchID: String, rootURL: URL) -> [String: GrowthParticipantState] {
        var states: [String: GrowthParticipantState] = [:]
        for uid in growth.sampleUIDs {
            let url = v2SampleDirectoryURL(rootURL, sampleUID: uid).appending(path: "sample.json")
            guard fileManager.fileExists(atPath: url.path) else { states[uid] = .deleted; continue }
            if let sample = decodeSample(from: url) {
                states[uid] = sample.deletedAt == nil ? .live : .trashed
            } else {
                states[uid] = .trashed   // unreadable: never presented as operable
            }
        }
        return states
    }

    @discardableResult
    func commitGrowthAppend(_ submission: GrowthAppendSubmission, rootURL: URL, rules: GrowthRules = .builtin, now: Date = Date()) throws -> GrowthCommitReceipt {
        GrowthCommitLock.lock.lock()
        defer { GrowthCommitLock.lock.unlock() }
        // Stored times have one-second precision; keep memory and disk identical.
        let now = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))

        let (url, object, record) = try loadForGrowthCommit(batchID: submission.batchID, rootURL: rootURL)
        let growthID = Self.deterministicGrowthID(batchID: submission.batchID, operationID: submission.operationID)
        let digest = submission.digest

        // Replay: same operation already applied. Nothing is written again.
        if let index = record.growths.firstIndex(where: { $0.id == growthID }) {
            guard record.growths[index].creation == GrowthOperationRecord(id: submission.operationID, digest: digest) else {
                throw GrowthCommitError.operationConflict(submission.operationID)
            }
            return GrowthCommitReceipt(growth: record.growths[index], fingerprint: record.growths[index].fingerprint, index: index, replayed: true)
        }

        try validateParticipants(submission.sampleUIDs, batchID: submission.batchID, rootURL: rootURL, requireOperable: submission.sampleUIDs)
        try checkOrder(submission.orderCheck, growths: record.growths, targets: submission.sampleUIDs)

        let normalized = GrowthNormalizer.normalize(
            fields: submission.fields, growthTypeID: submission.growthTypeID, origin: submission.origin, rules: rules,
            enforceRequired: !submission.origin.isHistorical
        )
        guard normalized.isValid else { throw GrowthCommitError.validation(normalized.issues) }

        let growth = LibraryGrowth(
            id: growthID, growthTypeId: submission.growthTypeID, occurredOn: normalized.occurredOn, sampleUIDs: submission.sampleUIDs,
            parameters: normalized.parameters, provenance: normalized.provenance, pending: normalized.pending, rulesVersion: rules.version,
            creation: GrowthOperationRecord(id: submission.operationID, digest: digest), recordedAt: now, updatedAt: now
        )
        var growths = record.growths
        growths.append(growth)
        try writeGrowths(growths, into: object, at: url, batchID: submission.batchID, rootURL: rootURL)
        return GrowthCommitReceipt(growth: growth, fingerprint: growth.fingerprint, index: growths.count - 1, replayed: false)
    }

    @discardableResult
    func commitGrowthEdit(_ edit: GrowthEditSubmission, rootURL: URL, rules: GrowthRules = .builtin, now: Date = Date()) throws -> GrowthCommitReceipt {
        GrowthCommitLock.lock.lock()
        defer { GrowthCommitLock.lock.unlock() }
        // Stored times have one-second precision; keep memory and disk identical.
        let now = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))

        let (url, object, record) = try loadForGrowthCommit(batchID: edit.batchID, rootURL: rootURL)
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
                let sampleURL = v2SampleDirectoryURL(rootURL, sampleUID: uid).appending(path: "sample.json")
                return decodeSample(from: sampleURL).map { $0.deletedAt == nil && $0.batchId == edit.batchID } ?? false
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

        var growths = record.growths
        growths[index] = updated
        try writeGrowths(growths, into: object, at: url, batchID: edit.batchID, rootURL: rootURL)
        return GrowthCommitReceipt(growth: updated, fingerprint: updated.fingerprint, index: index, replayed: false)
    }

    // MARK: Validation

    private func validateParticipants(_ uids: [String], batchID: String, rootURL: URL, requireOperable: [String]) throws {
        guard !uids.isEmpty else { throw GrowthCommitError.noParticipants }
        var seen = Set<String>()
        var duplicates: [String] = []
        for uid in uids where !seen.insert(uid).inserted { duplicates.append(uid) }
        guard duplicates.isEmpty else { throw GrowthCommitError.duplicateSampleUIDs(Array(Set(duplicates)).sorted()) }
        for uid in requireOperable {
            let url = v2SampleDirectoryURL(rootURL, sampleUID: uid).appending(path: "sample.json")
            guard fileManager.fileExists(atPath: url.path) else { throw GrowthCommitError.sampleNotFound(uid) }
            guard let sample = decodeSample(from: url) else { throw GrowthCommitError.sampleUnreadable(uid) }
            guard sample.batchId == batchID else { throw GrowthCommitError.sampleNotInBatch(sampleUID: uid, batchID: batchID) }
            guard sample.deletedAt == nil else { throw GrowthCommitError.sampleTrashed(uid) }
        }
    }

    private func checkOrder(_ check: GrowthOrderCheck, growths: [LibraryGrowth], targets: [String]) throws {
        guard case .observedTail(let tail) = check else { return }
        let start: Int
        if let tail {
            guard let index = growths.firstIndex(where: { $0.id == tail }) else { throw GrowthCommitError.unknownOrderBasis(tail) }
            start = index + 1
        } else {
            start = 0
        }
        let later = growths[start...].filter { growth in growth.sampleUIDs.contains { targets.contains($0) } }
        guard later.isEmpty else { throw GrowthCommitError.orderUncertain(laterGrowthIDs: later.map(\.id)) }
    }

    static func deterministicGrowthID(batchID: String, operationID: String) -> String {
        "grw_" + String(GrowthDigest.hex("growth|\(batchID)|\(operationID)").prefix(24))
    }

    // MARK: Disk access (all Growth writes go through here)

    private func loadForGrowthCommit(batchID: String, rootURL: URL) throws -> (URL, [String: Any], GrowthBatchRecord) {
        let layout = resolveLayout(at: rootURL)
        if case let .invalid(error) = layout { throw error }
        guard layout.isV2 else { throw GrowthCommitError.requiresV2Library }
        let url = v2BatchDirectoryURL(rootURL, batchID: batchID).appending(path: "batch.json")
        let object = try readBatchObject(at: url, batchID: batchID)
        return (url, object, try parseGrowthRecord(from: object, batchID: batchID))
    }

    private func readBatchObject(at url: URL, batchID: String) throws -> [String: Any] {
        guard fileManager.fileExists(atPath: url.path) else { throw GrowthCommitError.batchNotFound(batchID) }
        guard let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw GrowthCommitError.batchUnreadable(batchID)
        }
        return object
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

    private func writeGrowths(_ growths: [LibraryGrowth], into object: [String: Any], at url: URL, batchID: String, rootURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let growthsObject = try JSONSerialization.jsonObject(with: try encoder.encode(growths))
        var updated = object
        updated[Self.growthsKey] = growthsObject
        updated[Self.growthSchemaKey] = GrowthBatchRecord.supportedSchemaVersion
        try LibraryWriteLease.shared.ensureWritable(url)
        let data = try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
        let batchURL = url.deletingLastPathComponent()
        invalidateNodeCache(at: batchURL)
        invalidateNodeCache(at: batchURL.deletingLastPathComponent())
    }

    // MARK: Legacy write protection (used by the V2 batch writer)

    /// Writes a V2 batch payload without erasing what the typed payload does not know about:
    /// the Growth section, the schema marker and any unknown top-level field are kept. Once a Batch has
    /// adopted the Growth contract, the legacy Batch-level growth numerics are closed to the old paths.
    func writeV2BatchPayload<T: Encodable>(_ payload: T, to url: URL, batchID: String) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let payloadData = try encoder.encode(payload)
        guard let payloadObject = (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any] else {
            try writeJSONChecked(payload, to: url)
            return
        }
        // Same lock as Growth commits: a legacy Batch write can never interleave with one.
        GrowthCommitLock.lock.lock()
        defer { GrowthCommitLock.lock.unlock() }
        // A missing file may be created; an unreadable existing one is never overwritten.
        guard fileManager.fileExists(atPath: url.path) else {
            try writeJSONChecked(payload, to: url)
            return
        }
        guard let existingData = try? Data(contentsOf: url),
              let existing = (try? JSONSerialization.jsonObject(with: existingData)) as? [String: Any] else {
            throw LibraryDrawerError.batchFileUnreadable(batchId: batchID)
        }
        if existing[Self.growthSchemaKey] != nil {
            for key in Self.legacyGrowthKeys {
                let old = existing[key] as? [String: Any] ?? [:]
                let new = payloadObject[key] as? [String: Any] ?? [:]
                if !NSDictionary(dictionary: old).isEqual(to: new) {
                    throw LibraryDrawerError.growthContractBatchRejectsLegacyWrite(batchId: batchID)
                }
            }
        }
        guard !Set(existing.keys).isSubset(of: Set(payloadObject.keys)) else {
            try writeJSONChecked(payload, to: url)
            return
        }
        var merged = existing
        for (key, value) in payloadObject { merged[key] = value }
        try LibraryWriteLease.shared.ensureWritable(url)
        let data = try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }
}
