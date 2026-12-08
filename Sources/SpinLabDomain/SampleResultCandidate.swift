import Foundation

/// One computed (or manually corrected) Workbench value the user may explicitly assign to a Sample Result
/// (Task 12, design §3). In-memory and one-shot: never persisted, never written to a Pack. `runToken` /
/// `overrideRevision` only decide whether it is still current.
package struct SampleResultCandidate: Equatable, Sendable, Identifiable {
    package enum Origin: Equatable, Sendable {
        case computed
        case manualOverride(reason: String)
    }

    /// "Hc" / "R_AHE"; display only.
    package let metricName: String
    /// Always finite.
    package let value: Double
    /// Canonical unit of the metric ("T" / "Ω").
    package let unit: String
    package let sourceSampleKey: String
    /// Batch of the originating hit; used on confirmation to re-resolve the target Sample from disk.
    package let sourceBatchID: String
    /// Source file name and channel; display only.
    package let inputSummary: String
    /// Verbatim conditions of the selection that produced the surviving curve; empty means unknown.
    package let conditions: [String: String]
    package let origin: Origin
    /// The analysis run that produced it.
    package let runToken: UInt64
    /// Only for `.manualOverride`: the override revision it was built from.
    package let overrideRevision: UInt64?
    /// Standard (V2) inputs only: the Sample UID, Dataset and Dataset revision the value was computed from.
    /// The target Sample is resolved from the UID, never from names; a changed revision makes it stale.
    package var sourceSampleUID: String? = nil
    package var sourceDatasetID: String? = nil
    package var sourceDatasetRevision: Int? = nil

    package var id: String {
        let originKey: String
        switch origin {
        case .computed: originKey = "computed"
        case .manualOverride: originKey = "override"
        }
        return "\(sourceSampleKey)|\(metricName)|\(originKey)"
    }

    package init(
        metricName: String,
        value: Double,
        unit: String,
        sourceSampleKey: String,
        sourceBatchID: String,
        inputSummary: String,
        conditions: [String: String],
        origin: Origin,
        runToken: UInt64,
        overrideRevision: UInt64?,
        sourceSampleUID: String? = nil,
        sourceDatasetID: String? = nil,
        sourceDatasetRevision: Int? = nil
    ) {
        self.metricName = metricName
        self.value = value
        self.unit = unit
        self.sourceSampleKey = sourceSampleKey
        self.sourceBatchID = sourceBatchID
        self.inputSummary = inputSummary
        self.conditions = conditions
        self.origin = origin
        self.runToken = runToken
        self.overrideRevision = overrideRevision
        self.sourceSampleUID = sourceSampleUID
        self.sourceDatasetID = sourceDatasetID
        self.sourceDatasetRevision = sourceDatasetRevision
    }
}

/// Per-sample verdict of the candidate builder. Decided on the final curves, not on the selection count.
package enum AHECandidateAvailability: Equatable, Sendable {
    case available(AHECandidateBase)
    case unavailable(reason: String)
}

/// Run-independent facts about the one surviving curve of a Sample.
package struct AHECandidateBase: Equatable, Sendable {
    package let sourceSampleKey: String
    package let sourceBatchID: String
    package let inputSummary: String
    package let conditions: [String: String]
    package let hc: Double
    package let rAHE: Double
    package var sourceSampleUID: String? = nil
    package var sourceDatasetID: String? = nil
    package var sourceDatasetRevision: Int? = nil

    package init(
        sourceSampleKey: String,
        sourceBatchID: String,
        inputSummary: String,
        conditions: [String: String],
        hc: Double,
        rAHE: Double,
        sourceSampleUID: String? = nil,
        sourceDatasetID: String? = nil,
        sourceDatasetRevision: Int? = nil
    ) {
        self.sourceSampleKey = sourceSampleKey
        self.sourceBatchID = sourceBatchID
        self.inputSummary = inputSummary
        self.conditions = conditions
        self.hc = hc
        self.rAHE = rAHE
        self.sourceSampleUID = sourceSampleUID
        self.sourceDatasetID = sourceDatasetID
        self.sourceDatasetRevision = sourceDatasetRevision
    }
}
