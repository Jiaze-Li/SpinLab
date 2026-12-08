import Foundation

// MARK: - Primitive value types

package struct SourcedValue: Codable, Hashable, Sendable {
    package var value: String
    package var source: String  // ruleRef string per §1.1

    package init(
        value: String,
        source: String
    ) {
        self.value = value
        self.source = source
    }
}

package struct ManualValueOverride: Codable, Hashable, Sendable {
    package var value: String
    package var reason: String
    package var at: Date

    package init(
        value: String,
        reason: String,
        at: Date
    ) {
        self.value = value
        self.reason = reason
        self.at = at
    }
}

package enum WorkflowSource: String, Codable, Hashable, Sendable {
    case auto
    case manual
}

// MARK: - Composite sidecar types

package struct SidecarUserOverrides: Codable, Hashable, Sendable {
    package var conditions: [String: ManualValueOverride]
    package static let empty = SidecarUserOverrides(conditions: [:])

    package init(
        conditions: [String: ManualValueOverride]
    ) {
        self.conditions = conditions
    }
}

package struct SidecarRuleFields: Codable, Hashable, Sendable {
    package var sampleID: SourcedValue?                 // nil when rule didn't match
    package var conditions: [String: SourcedValue]
    package var substrateTags: [SourcedValue]

    package init(
        sampleID: SourcedValue?,
        conditions: [String: SourcedValue],
        substrateTags: [SourcedValue]
    ) {
        self.sampleID = sampleID
        self.conditions = conditions
        self.substrateTags = substrateTags
    }
}

package struct SidecarRuleSnapshot: Codable, Hashable, Sendable {
    package var ruleSetVersion: Int
    package var ruleSetFingerprint: String
    package var appliedAt: Date
    package var fields: SidecarRuleFields

    package init(
        ruleSetVersion: Int,
        ruleSetFingerprint: String,
        appliedAt: Date,
        fields: SidecarRuleFields
    ) {
        self.ruleSetVersion = ruleSetVersion
        self.ruleSetFingerprint = ruleSetFingerprint
        self.appliedAt = appliedAt
        self.fields = fields
    }
}

// MARK: - SpinLabFileSidecar (v2)

package struct SpinLabFileSidecar: Codable, Hashable, Sendable {
    package var version: Int                            // = 2
    package var workflow: String
    package var autoDetectedWorkflow: String
    package var workflowOverride: String?
    package var workflowSource: WorkflowSource
    package var workflowDisplayName: String
    package var channels: [String]
    package var sourceFilePath: String
    package var appliedAt: Date
    package var ruleSnapshot: SidecarRuleSnapshot
    package var userOverrides: SidecarUserOverrides
    /// Canonical TestRecord sample identity — the final RouteTarget.sampleId at apply
    /// time, already guaranteed to equal LibrarySample.id. Distinct from
    /// ruleSnapshot.fields.sampleID, which remains rule-output provenance only.
    /// Optional for backward compatibility with sidecars written before this field existed.
    package var sampleKey: String?
    /// The measurement's actual clock time, NOT sidecar/import/recompute write time
    /// (that remains `appliedAt`). Optional for backward compatibility.
    package var measurementTimestamp: SidecarMeasurementTimestamp?

    package init(
        workflow: String,
        autoDetectedWorkflow: String? = nil,
        workflowOverride: String? = nil,
        workflowSource: WorkflowSource? = nil,
        workflowDisplayName: String,
        channels: [String],
        sourceFilePath: String,
        appliedAt: Date,
        ruleSnapshot: SidecarRuleSnapshot,
        userOverrides: SidecarUserOverrides = .empty,
        sampleKey: String? = nil,
        measurementTimestamp: SidecarMeasurementTimestamp? = nil
    ) {
        self.version = 2
        self.workflow = workflow
        self.autoDetectedWorkflow = Self.trimmedNonEmpty(autoDetectedWorkflow) ?? workflow
        self.workflowOverride = Self.trimmedNonEmpty(workflowOverride)
        if let workflowSource {
            self.workflowSource = workflowSource
        } else if self.workflowOverride != nil || self.workflow != self.autoDetectedWorkflow {
            self.workflowSource = .manual
        } else {
            self.workflowSource = .auto
        }
        self.workflowDisplayName = workflowDisplayName
        self.channels = channels
        self.sourceFilePath = sourceFilePath
        self.appliedAt = appliedAt
        self.ruleSnapshot = ruleSnapshot
        self.userOverrides = userOverrides
        self.sampleKey = sampleKey
        self.measurementTimestamp = measurementTimestamp
    }

    // MARK: Custom Codable — handles v1 → v2 migration on decode

    private enum CodingKeys: String, CodingKey {
        case version, workflow, autoDetectedWorkflow, workflowOverride, workflowSource, workflowDisplayName, channels, sourceFilePath, appliedAt
        case ruleSnapshot, userOverrides
        case sampleKey, measurementTimestamp
        case v1Conditions = "conditions"        // v1-only key; not emitted on encode
    }

    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let detectedVersion = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        workflow = try c.decodeIfPresent(String.self, forKey: .workflow) ?? ""
        autoDetectedWorkflow = Self.trimmedNonEmpty(try c.decodeIfPresent(String.self, forKey: .autoDetectedWorkflow)) ?? workflow
        workflowOverride = Self.trimmedNonEmpty(try c.decodeIfPresent(String.self, forKey: .workflowOverride))
        workflowSource = try c.decodeIfPresent(WorkflowSource.self, forKey: .workflowSource)
            ?? (workflowOverride != nil ? .manual : .auto)
        workflowDisplayName = try c.decodeIfPresent(String.self, forKey: .workflowDisplayName) ?? workflow
        channels = try c.decodeIfPresent([String].self, forKey: .channels) ?? []
        sourceFilePath = try c.decodeIfPresent(String.self, forKey: .sourceFilePath) ?? ""
        appliedAt = try c.decodeIfPresent(Date.self, forKey: .appliedAt) ?? .now
        // Absent on sidecars written before Phase 1 of the TestRecord architecture — nil is expected.
        sampleKey = try c.decodeIfPresent(String.self, forKey: .sampleKey)
        measurementTimestamp = try c.decodeIfPresent(SidecarMeasurementTimestamp.self, forKey: .measurementTimestamp)

        if detectedVersion >= 2 {
            version = detectedVersion
            ruleSnapshot = try c.decode(SidecarRuleSnapshot.self, forKey: .ruleSnapshot)
            userOverrides = try c.decodeIfPresent(SidecarUserOverrides.self, forKey: .userOverrides) ?? .empty
        } else {
            // v1 → v2 in-memory migration; caller is responsible for atomic write-back.
            version = 2
            autoDetectedWorkflow = workflow
            workflowOverride = nil
            workflowSource = .auto
            let v1Conditions = try c.decodeIfPresent([String: String].self, forKey: .v1Conditions) ?? [:]
            let migratedConditions: [String: SourcedValue] = v1Conditions.reduce(into: [:]) { acc, pair in
                acc[pair.key] = SourcedValue(
                    value: pair.value,
                    source: RuleRef.migrationV1(fieldPath: "conditions.\(pair.key)")
                )
            }
            ruleSnapshot = SidecarRuleSnapshot(
                ruleSetVersion: 0,
                ruleSetFingerprint: "legacy:v1-unknown",
                appliedAt: appliedAt,
                fields: SidecarRuleFields(
                    sampleID: nil,
                    conditions: migratedConditions,
                    substrateTags: []
                )
            )
            userOverrides = .empty
        }
    }

    package func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(workflow, forKey: .workflow)
        try c.encode(autoDetectedWorkflow, forKey: .autoDetectedWorkflow)
        try c.encodeIfPresent(workflowOverride, forKey: .workflowOverride)
        try c.encode(workflowSource, forKey: .workflowSource)
        try c.encode(workflowDisplayName, forKey: .workflowDisplayName)
        try c.encode(channels, forKey: .channels)
        try c.encode(sourceFilePath, forKey: .sourceFilePath)
        try c.encode(appliedAt, forKey: .appliedAt)
        try c.encode(ruleSnapshot, forKey: .ruleSnapshot)
        try c.encode(userOverrides, forKey: .userOverrides)
        try c.encodeIfPresent(sampleKey, forKey: .sampleKey)
        try c.encodeIfPresent(measurementTimestamp, forKey: .measurementTimestamp)
        // v1Conditions is intentionally NOT encoded (top-level `conditions` is a v1-only field)
    }
}

// MARK: - Effective value accessors

extension SpinLabFileSidecar {
    package var resolvedWorkflow: String {
        Self.trimmedNonEmpty(workflowOverride)
        ?? Self.trimmedNonEmpty(autoDetectedWorkflow)
        ?? Self.trimmedNonEmpty(workflow)
        ?? ""
    }

    /// userOverrides.conditions layered on top of ruleSnapshot.fields.conditions.
    package var effectiveConditions: [String: String] {
        var result = ruleSnapshot.fields.conditions.mapValues(\.value)
        for (key, override) in userOverrides.conditions {
            result[key] = override.value
        }
        return result
    }

    package func isConditionManuallyOverridden(_ id: String) -> Bool {
        userOverrides.conditions[id] != nil
    }

    /// "manual" when user-overridden, otherwise the ruleRef string.
    package func effectiveConditionSource(_ id: String) -> String? {
        if userOverrides.conditions[id] != nil { return "manual" }
        return ruleSnapshot.fields.conditions[id]?.source
    }

    /// Rule-layer value before any userOverride (UI mixed-state tooltip use).
    package func ruleSnapshotConditionValue(_ id: String) -> String? {
        ruleSnapshot.fields.conditions[id]?.value
    }

    package var effectiveSampleID: String? { ruleSnapshot.fields.sampleID?.value }
    package var effectiveSubstrateTags: [String] { ruleSnapshot.fields.substrateTags.map(\.value) }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
