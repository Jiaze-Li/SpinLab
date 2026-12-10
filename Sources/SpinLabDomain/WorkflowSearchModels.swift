import Foundation

package struct WorkflowSearchQuery: Codable, Hashable, Sendable {
    package var rawText: String

    package init(rawText: String) {
        self.rawText = rawText
    }
}

// MARK: - Numeric search support

/// Preferred display order for numeric fields. Aligned with Library UI.
package enum NumericFieldOrder {
    package static let preferred: [String] = [
        "生长温度", "氧压", "生长脉冲频率", "样品高度", "镜前能量",
        "激光器电压", "激光器输出能量", "预打次数", "生长次数",
        "能量", "电压", "温度", "磁场", "电阻"
    ]
    package static let oxygenFilterKeys = ["氧压"]
    package static let temperatureFilterKeys = ["生长温度", "温度"]
    package static let energyFilterKeys = ["能量", "激光器输出能量", "镜前能量"]
}

/// Unit suffix → canonical numeric field name mapping for search query parsing.
package enum NumericUnitMap {
    package static let entries: [(suffix: String, field: String)] = [
        ("mj", "能量"),
        ("mt", "氧压"),
        ("c", "生长温度"),
        ("kv", "电压"),
    ]

    /// Attempts to parse a raw token like "60mj" into (value, fieldName).
    /// Returns nil if the token doesn't match any known numeric+unit pattern.
    package static func parse(_ rawToken: String) -> (value: Double, field: String)? {
        let trimmed = rawToken
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: .punctuationCharacters)
            .lowercased()
        guard !trimmed.isEmpty else { return nil }
        for entry in entries {
            if trimmed.hasSuffix(entry.suffix) {
                let numPart = String(trimmed.dropLast(entry.suffix.count))
                if let value = Double(numPart), value != 0 {
                    return (value, entry.field)
                }
            }
        }
        return nil
    }

    /// Default relative tolerance (±6%).
    package static let relativeTolerance: Double = 0.06
    /// Minimum absolute tolerance floor.
    package static let absoluteToleranceFloor: Double = 1.0

    /// Computes tolerance for a given value: max(|value| × 6%, 1.0).
    package static func tolerance(for value: Double) -> Double {
        max(abs(value) * relativeTolerance, absoluteToleranceFloor)
    }
}

/// Typed input reference for a Workbench hit. Legacy hits carry no reference and are identified by
/// their sidecar path; a standard Dataset is identified by its asset ID, never by a path or file name.
package enum WorkbenchInputRef: Codable, Hashable, Sendable {
    case datasetV2(datasetID: String, sourceID: String, sampleUID: String, originalFileName: String, channelIDs: [String])

    package var stableID: String {
        switch self {
        case let .datasetV2(datasetID, _, _, _, _): return datasetID
        }
    }

    package var datasetID: String {
        switch self {
        case let .datasetV2(datasetID, _, _, _, _): return datasetID
        }
    }
}

package struct WorkflowMeasurementSearchHit: Identifiable, Codable, Hashable, Sendable {
    package var sidecarPath: String
    package var measurementFilePath: String
    package var sourceFilePath: String
    package var workflowID: String
    package var workflowDisplayName: String
    package var workflowCanonicalID: String
    package var batchID: String
    package var sampleKey: String
    package var sampleSubstrate: String
    package var conditions: [String: String]
    /// Typed condition values delivered directly to workflows (#407).
    package var typedConditions: [String: TypedConditionValue] = [:]
    package var channels: [String]
    package var appliedAt: Date
    /// Projected verbatim from sidecar.measurementTimestamp (Phase 1 TestRecord fact) —
    /// not reinterpreted, not backed by appliedAt. nil for sidecars that never resolved
    /// one (including all pre-Phase-1 sidecars). Not yet consumed for
    /// sorting/filtering/display — that is deferred to the Workbench-facing phase.
    package var measurementTimestamp: SidecarMeasurementTimestamp? = nil
    /// Set only for standard (V2) Datasets; nil for legacy sidecar hits. For a V2 hit the path fields are
    /// empty and every consumer must key on this reference instead.
    package var inputRef: WorkbenchInputRef? = nil

    /// TEMPORARY IDENTITY DEBT: hit.id is the sidecar's file path, not a stable
    /// TestRecord identity. This is intentional for Phase 2 — Selection and Analysis
    /// Packs key off this value today, so changing it is deferred to the testRecordID
    /// migration in a later phase.
    package var id: String { inputRef?.stableID ?? sidecarPath }

    /// The file's name; a standard Dataset has no path, its name comes from the stored Source.
    package var fileName: String {
        if case let .datasetV2(_, _, _, originalFileName, _)? = inputRef { return originalFileName }
        return measurementFilePath.components(separatedBy: "/").last ?? id
    }

    package var temperatureK: Double? {
        TypedConditionAccessor.temperatureK(typed: typedConditions, conditions: conditions)
    }

    package var fieldT: Double? {
        TypedConditionAccessor.fieldT(typed: typedConditions, conditions: conditions)
    }

    package var phiOffsetDeg: Double? {
        TypedConditionAccessor.phiOffsetDeg(typed: typedConditions, conditions: conditions)
    }

    package var deviceName: String? {
        TypedConditionAccessor.deviceName(typed: typedConditions, conditions: conditions)
    }

    package var conditionSummary: String {
        guard !conditions.isEmpty else {
            return "-"
        }
        return conditions
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ", ")
    }

    package init(
        sidecarPath: String,
        measurementFilePath: String,
        sourceFilePath: String,
        workflowID: String,
        workflowDisplayName: String,
        workflowCanonicalID: String,
        batchID: String,
        sampleKey: String,
        sampleSubstrate: String,
        conditions: [String: String],
        typedConditions: [String: TypedConditionValue] = [:],
        channels: [String],
        appliedAt: Date,
        measurementTimestamp: SidecarMeasurementTimestamp? = nil,
        inputRef: WorkbenchInputRef? = nil
    ) {
        self.sidecarPath = sidecarPath
        self.measurementFilePath = measurementFilePath
        self.sourceFilePath = sourceFilePath
        self.workflowID = workflowID
        self.workflowDisplayName = workflowDisplayName
        self.workflowCanonicalID = workflowCanonicalID
        self.batchID = batchID
        self.sampleKey = sampleKey
        self.sampleSubstrate = sampleSubstrate
        self.conditions = conditions
        self.typedConditions = typedConditions
        self.channels = channels
        self.appliedAt = appliedAt
        self.measurementTimestamp = measurementTimestamp
        self.inputRef = inputRef
    }
}
