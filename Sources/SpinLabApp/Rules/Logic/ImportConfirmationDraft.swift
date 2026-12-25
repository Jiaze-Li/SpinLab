import Foundation
import SpinLabDomain

/// One target Sample of a V2 deposit (WP1 §3.2). Each target has its own stable operation ID, its own
/// effective channels and its own progress; nothing is shared across Samples.
struct V2IngestTarget: Codable, Equatable, Identifiable {
    var sampleUID: String
    /// Created when the target is added and never regenerated for the same request.
    var ingestOperationID: String
    /// `nil` = channels not confirmed (not "all channels").
    var effectiveChannelIDs: [String]?
    /// The device the user typed for a channel, when one Sample owns several channels of the file.
    var channelDevices: [String: String]? = nil
    var reuseSourceID: String?
    /// Set once the original file is stored for this target; from then on the target is read-only.
    var ingestedSourceID: String?
    /// Set once standardization reached a final answer (`standardized` or `not standardized`).
    var standardizationFinished: Bool
    /// Set when the stored copy failed verification; the entry may then be moved out of the queue.
    var sourceUnavailableReason: String?
    /// Set when standardization can never succeed for this task; the entry may be moved out of the queue.
    var conflictReason: String? = nil

    var id: String { sampleUID }
    var isIngested: Bool { ingestedSourceID != nil }

    /// What the user typed for the channel, else what the channel's own part of the file name says.
    func channelDevice(_ channel: String, hints: [SpinLabDomain.ParsedChannelHint]) -> String {
        channelDevices?[channel] ?? hints.first { $0.channel == channel }?.device ?? ""
    }

    /// A stored target is locked. An emptied field stays empty; it does not return to the file name's value.
    mutating func setChannelDevice(_ value: String, for channel: String) {
        guard !isIngested else { return }
        channelDevices = (channelDevices ?? [:]).merging([channel: value]) { $1 }
        reuseSourceID = nil
    }

    init(
        sampleUID: String, ingestOperationID: String = UUID().uuidString,
        effectiveChannelIDs: [String]? = nil, reuseSourceID: String? = nil,
        ingestedSourceID: String? = nil, standardizationFinished: Bool = false
    ) {
        self.sampleUID = sampleUID
        self.ingestOperationID = ingestOperationID
        self.effectiveChannelIDs = effectiveChannelIDs
        self.reuseSourceID = reuseSourceID
        self.ingestedSourceID = ingestedSourceID
        self.standardizationFinished = standardizationFinished
        self.sourceUnavailableReason = nil
    }
}

struct PendingImportConfirmationDraft: Equatable {
    static let noProjectOption = "None"

    var batchName: String
    var sampleName: String
    var measurementName: String
    /// ID matching a WorkflowDefinition.id in the WorkflowRegistry.
    var workflowID: String
    /// Condition field values keyed by WorkflowConditionField.definitionID (e.g. "temperature", "device").
    var conditionValues: [String: String]
    var selectedExistingProjectName: String
    var newProjectName: String
    var v2Targets: [V2IngestTarget]
    /// A saved draft whose earlier version listed more than one target is not guessed at (design §3.2).
    var v2LegacyTargetsDiscarded: Bool
    /// Store the original file and never make a Dataset of it: no mapping describes what its columns mean.
    var originalOnly = false

    var isValid: Bool {
        !sampleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !measurementName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var resolvedProjectName: String? {
        let newName = Self.normalized(newProjectName)
        if let newName {
            return newName
        }

        guard selectedExistingProjectName != Self.noProjectOption else {
            return nil
        }
        return Self.normalized(selectedExistingProjectName)
    }

    init(
        batchName: String,
        sampleName: String,
        measurementName: String,
        workflowID: String,
        conditionValues: [String: String],
        selectedExistingProjectName: String,
        newProjectName: String,
        v2Targets: [V2IngestTarget] = [],
        v2LegacyTargetsDiscarded: Bool = false
    ) {
        self.batchName = batchName
        self.sampleName = sampleName
        self.measurementName = measurementName
        self.workflowID = workflowID
        self.conditionValues = conditionValues
        self.selectedExistingProjectName = selectedExistingProjectName
        self.newProjectName = newProjectName
        self.v2Targets = v2Targets
        self.v2LegacyTargetsDiscarded = v2LegacyTargetsDiscarded
    }

    static func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension PendingImportConfirmationDraft: Codable {
    private enum CodingKeys: String, CodingKey {
        case batchName, sampleName, measurementName
        case workflowID
        case conditionValues
        case selectedExistingProjectName, newProjectName
        case v2Targets
        case v2TargetSampleUID, v2TargetSampleUIDs, v2OperationID, v2ReuseSourceID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        batchName = try c.decodeIfPresent(String.self, forKey: .batchName) ?? ""
        sampleName = try c.decodeIfPresent(String.self, forKey: .sampleName) ?? ""
        measurementName = try c.decodeIfPresent(String.self, forKey: .measurementName) ?? ""
        selectedExistingProjectName = try c.decodeIfPresent(String.self, forKey: .selectedExistingProjectName) ?? Self.noProjectOption
        newProjectName = try c.decodeIfPresent(String.self, forKey: .newProjectName) ?? ""
        workflowID = try c.decodeIfPresent(String.self, forKey: .workflowID) ?? ""
        conditionValues = try c.decodeIfPresent([String: String].self, forKey: .conditionValues) ?? [:]
        v2LegacyTargetsDiscarded = false
        if let targets = try c.decodeIfPresent([V2IngestTarget].self, forKey: .v2Targets) {
            v2Targets = targets
        } else if let single = try c.decodeIfPresent(String.self, forKey: .v2TargetSampleUID), !single.isEmpty {
            // Old single-target draft: becomes one target without channels, keeping its operation ID.
            let operationID = try c.decodeIfPresent(String.self, forKey: .v2OperationID) ?? UUID().uuidString
            let reuse = try c.decodeIfPresent(String.self, forKey: .v2ReuseSourceID)
            v2Targets = [V2IngestTarget(sampleUID: single, ingestOperationID: operationID, reuseSourceID: reuse)]
        } else {
            v2Targets = []
            if let legacy = try c.decodeIfPresent([String].self, forKey: .v2TargetSampleUIDs), legacy.count > 1 {
                v2LegacyTargetsDiscarded = true
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(batchName, forKey: .batchName)
        try c.encode(sampleName, forKey: .sampleName)
        try c.encode(measurementName, forKey: .measurementName)
        try c.encode(workflowID, forKey: .workflowID)
        try c.encode(conditionValues, forKey: .conditionValues)
        try c.encode(selectedExistingProjectName, forKey: .selectedExistingProjectName)
        try c.encode(newProjectName, forKey: .newProjectName)
        if !v2Targets.isEmpty { try c.encode(v2Targets, forKey: .v2Targets) }
    }
}
