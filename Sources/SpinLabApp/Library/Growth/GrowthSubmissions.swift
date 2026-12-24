import Foundation

// What the Growth commit boundary (`LibraryStore+Growth`) is asked to do, what it answers and why it refuses.

/// How an Add Layer request proves the order it was made against. A request that arrives after other
/// growths already involve its target Samples must not silently take "arrival order" as the real
/// growth order.
enum GrowthOrderCheck: Hashable, Sendable {
    /// The Batch's last Growth ID the submitter saw (nil = the Batch had no Growth).
    case observedTail(String?)
    /// The user has explicitly confirmed that this Growth happened after the later ones.
    case acknowledged

    func verify(growths: [LibraryGrowth], targets: [String]) throws {
        guard case .observedTail(let tail) = self else { return }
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
    /// Tag ID → where its value really came from, when `fields` holds a reviewed reading of other text.
    var provenance: [String: GrowthProvenance] = [:]

    var digest: String {
        let read = provenance.sorted { $0.key < $1.key }.map { "\($0.key)<\($0.value.kind.rawValue)|\($0.value.raw ?? "")|\($0.value.rule ?? "")" }
        return GrowthDigest.hex((["append", batchID, growthTypeID] + fields.map { "\($0.key)=\($0.value)" } + ["samples"] + sampleUIDs
                                 + (read.isEmpty ? [] : ["provenance"] + read)).joined(separator: "\n"))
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
