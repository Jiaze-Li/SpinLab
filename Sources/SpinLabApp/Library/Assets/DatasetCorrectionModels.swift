import Foundation

// MARK: - Task 11 P2a-2 — formal scientific correction of a table Dataset (design-11-p2 §5.2)
//
// The Source bytes are standardized again under an explicitly confirmed context and profile. The
// Source context, channels, audit row, Dataset revision, standardization outcome, dependent Live
// states and the operation receipt are committed in one SQLite transaction, on top of the ordinary
// revision staging/publish/recovery steps. Any refusal leaves everything as it was.

/// Exactly what the user confirmed. It is stored with the operation and binds its ID.
struct DatasetCorrectionRequest: Codable, Equatable, Sendable {
    var sourceID: String
    var datasetID: String
    /// The owning Sample the user was looking at. A correction never changes ownership.
    var sampleUID: String
    var expectedRevision: Int
    /// Digest of the confirmed context the correction started from.
    var expectedContextDigest: String
    /// `nil` = keep.
    var workflowID: String? = nil
    /// Conditions to set; keys not listed keep their stored value.
    var conditions: [String: String] = [:]
    /// The complete new channel list; `nil` = keep.
    var effectiveChannels: [EffectiveChannel]? = nil
    var profileID: String
    var profileHash: String
    /// The user confirmed that the Sample's signals now come from other channels or source columns.
    var confirmsSignalSourceChange: Bool = false
}

struct CorrectionSignalColumn: Codable, Equatable, Sendable {
    let sourceColumnIndex: Int
    let name: String
    let quantity: String
}

/// One independent signal group: a channel and the source columns that carry its Sample signals.
struct CorrectionSignalGroup: Codable, Equatable, Sendable {
    let channel: String
    let columns: [CorrectionSignalColumn]
}

/// Everything a Mapping Profile says about one column, so a change of meaning is visible even when
/// the profile ID and the source columns stay the same.
struct CorrectionColumnMeaning: Codable, Equatable, Sendable {
    let sourceColumnIndex: Int
    let name: String
    let channel: String
    let quantity: String
    /// Unit the values are read as from the original file.
    let sourceUnit: String
    let role: String?
    let harmonic: String
    let component: String?
    let amplitudeBasis: String?
    let valueOrigin: String

    var meaning: String {
        [
            "\(quantity) on \(channel)", "file unit \(sourceUnit)", role.map { "role \($0)" }, harmonic,
            component.map { "component \($0)" }, amplitudeBasis.map { "amplitude \($0)" }, valueOrigin
        ].compactMap { $0 }.joined(separator: ", ")
    }

    var label: String { "Column \(sourceColumnIndex + 1) “\(name)”" }
}

struct CorrectionFacts: Codable, Equatable, Sendable {
    var workflowID: String?
    var conditions: [String: ContextConditionValue]
    var effectiveChannels: [EffectiveChannel]?
    /// `nil` = the Dataset is not mapped (codec version 1).
    var profileID: String?
    var profileHash: String?
    var profileSnapshotJSON: String?
    var signalGroups: [CorrectionSignalGroup]
    var profileVersion: Int? = nil
    /// Every mapped column, including axes and excitation that are not Sample signals.
    var columns: [CorrectionColumnMeaning] = []

    var mappingIdentity: String {
        guard let profileID else { return "not mapped (faithful copy of the file)" }
        let version = profileVersion.map { ", version \($0)" } ?? ""
        let content = profileHash.map { ", content \($0.prefix(12))" } ?? ""
        return profileID + version + content
    }
}

struct DatasetCorrectionPreview: Equatable, Sendable {
    let before: CorrectionFacts
    let after: CorrectionFacts
    let changedFields: [String]
    /// The signals would come from other channels or columns; the request must confirm that.
    let requiresSignalSourceConfirmation: Bool

    /// One line per column whose mapped meaning differs.
    var columnChanges: [String] {
        let old = Dictionary(before.columns.map { ($0.sourceColumnIndex, $0) }, uniquingKeysWith: { first, _ in first })
        let new = Dictionary(after.columns.map { ($0.sourceColumnIndex, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(old.keys).union(new.keys).sorted().compactMap { index in
            let was = old[index]?.meaning, now = new[index]?.meaning
            guard was != now, let label = (new[index] ?? old[index])?.label else { return nil }
            return "\(label): \(was ?? "not mapped") → \(now ?? "not mapped")"
        }
    }
}

struct DatasetCorrectionReceipt: Codable, Equatable, Sendable {
    let sourceID: String
    let datasetID: String
    let previousRevision: Int
    /// The revision this operation committed.
    let revision: Int
    let staleLiveAssetIDs: [String]
    let changedFields: [String]
    /// Revision of the Dataset when the receipt was read; `nil` = it no longer exists. Not stored.
    var currentRevision: Int? = nil

    var isSuperseded: Bool { currentRevision.map { $0 > revision } ?? false }
}

struct CorrectionProfileChoice: Equatable, Sendable, Identifiable {
    let id: String
    let displayName: String
    let workflowID: String
    let contentHash: String
}

/// What a correction starts from, for the user to see before changing anything.
struct DatasetCorrectionState: Equatable, Sendable {
    let sourceID: String
    let datasetID: String
    let sampleUID: String
    let originalFileName: String
    let revision: Int
    let contextDigest: String
    let current: CorrectionFacts
    /// Profiles of the readable Mapping Book whose workflow is enabled.
    let profiles: [CorrectionProfileChoice]
    /// Why no correction can be offered right now; `nil` = it can be tried.
    let unavailableReason: String?
    /// Set for the Dataset of one channel: then only its channel and device can be corrected.
    var channelID: String? = nil
}
