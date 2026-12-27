import Foundation

/// One standard Dataset, at one revision, that a value was computed from. Stored in `sample.json` with the
/// value (K8), so the key names are part of the file format.
package struct SampleResultSource: Codable, Hashable, Sendable {
    package let sampleUID: String
    package let datasetID: String
    package let revision: Int

    package init(sampleUID: String, datasetID: String, revision: Int) {
        self.sampleUID = sampleUID
        self.datasetID = datasetID
        self.revision = revision
    }
}

/// One computed (or manually corrected) Workbench value the user may explicitly assign to a Sample Result
/// (Task 12, design §3). In-memory and one-shot: never persisted, never written to a Pack. `runToken` /
/// the override `revision` only decide whether it is still current.
package struct SampleResultCandidate: Equatable, Sendable, Identifiable {
    package enum Origin: Equatable, Sendable {
        case computed
        /// `revision` is the override edit it was built from, so a later edit makes it stale.
        case manualOverride(reason: String, revision: UInt64)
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
    /// Every standard (V2) Dataset the value was computed from; empty for V1 inputs, which have no Dataset identity.
    /// The target Sample is resolved from their Sample UID, never from names; any changed revision makes it stale.
    package var sources: [SampleResultSource] = []
    /// Scientific doubts about the inputs that the user confirmed before the value was computed; stored with it.
    package var confirmations: [String] = []
    /// How the value was computed; stored with it. Absent when the workflow does not record it.
    package var method: SampleResultMethod? = nil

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
        sources: [SampleResultSource] = [],
        confirmations: [String] = [],
        method: SampleResultMethod? = nil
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
        self.sources = sources
        self.confirmations = confirmations
        self.method = method
    }
}

/// Per-sample verdict of the candidate builder. Decided on the final curves, not on the selection count.
package enum AHECandidateAvailability: Equatable, Sendable {
    case available(AHECandidateBase)
    case unavailable(reason: String)
}

/// Run-independent facts about the one surviving curve of a Sample. Hc and R_AHE fail independently.
package struct AHECandidateBase: Equatable, Sendable {
    package let sourceSampleKey: String
    package let sourceBatchID: String
    package let inputSummary: String
    package let conditions: [String: String]
    package let hc: Double?
    package let hcUnavailableReason: String?
    package let rAHE: Double?
    package let rAHEUnavailableReason: String?
    package var sources: [SampleResultSource] = []

    package init(
        sourceSampleKey: String,
        sourceBatchID: String,
        inputSummary: String,
        conditions: [String: String],
        hc: Double?,
        hcUnavailableReason: String? = nil,
        rAHE: Double?,
        rAHEUnavailableReason: String? = nil,
        sources: [SampleResultSource] = []
    ) {
        self.sourceSampleKey = sourceSampleKey
        self.sourceBatchID = sourceBatchID
        self.inputSummary = inputSummary
        self.conditions = conditions
        self.hc = hc
        self.hcUnavailableReason = hcUnavailableReason
        self.rAHE = rAHE
        self.rAHEUnavailableReason = rAHEUnavailableReason
        self.sources = sources
    }
}
