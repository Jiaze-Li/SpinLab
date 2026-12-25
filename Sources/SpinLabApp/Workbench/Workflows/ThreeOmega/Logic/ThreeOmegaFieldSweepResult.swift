import Foundation

/// One temperature's worth of processed field-sweep data.
struct ThreeOmegaFieldSweepResult: Codable, Hashable, Sendable, Identifiable {
    var id: String { "\(device)_\(String(format: "%.1f", temperatureK))K" }

    var temperatureK: Double
    var device: String

    /// Sample metadata carried from search hit for legend resolution (v5.3.4).
    /// Optional so legacy packs without this field decode safely.
    var sampleMetadata: [String: String]?

    /// Stable series identity injected from WorkflowMeasurementSearchHit.sampleKey (v5.3.6).
    /// nil in packs created before 5.3.6; used for drag-reorder and label remapping.
    var sampleID: String? = nil

    /// Measurement file path carried through ingestion so manifest sourceRef stays aligned
    /// after field sweeps are sorted by temperature.
    var sourceFilePath: String? = nil

    /// The originating `WorkflowMeasurementSearchHit.id` (sidecarPath), carried through so the
    /// rendered series can be looked up directly from Selected-hits state without fuzzy matching.
    /// Optional so legacy packs without this field decode safely.
    var sourceHitID: String? = nil

    /// Set only for a sweep read from a standard (V2) Dataset: the Dataset, device and harmonic behind it.
    var standardInput: ThreeOmegaStandardInput? = nil

    // Formula: R¹ω(H) = V¹ω_X(H) / I_rms   (Col[1] / I_rms)
    // Then centered: R¹ω_c(H) = R¹ω(H) - (max(R¹ω) + min(R¹ω)) / 2
    var hField: [Double]    // Tesla — canonical internal unit as of the Oe→Tesla migration
    var r1omega: [Double]   // Ω, centered
    var r3omega: [Double]   // Ω, centered

    // I_rms — carried from LVM file for RAHE(3ω) derivation.
    var iRms: Double

    /// Excitation frequency in Hz when recorded by the source (nil for legacy LVM without frequency).
    var frequencyHz: Double? = nil

    // Formula: R¹ω_AHE = (b⁺ - b⁻) / 2  (HFE on col9)
    //   b⁺ = linear fit intercept at H=0 for H > 0.7×Hmax
    //   b⁻ = linear fit intercept at H=0 for H < -0.7×Hmax
    var rahe1omega: Double?     // Ω, HFE on col9
    var rahe1omegaWA: Double?   // Ω, WA on col9

    // Formula: R_mid = (max(R) + min(R)) / 2
    // Hc = |H_asc − H_desc| / 2 (loop half-width) from midpoint crossings on the ascending and
    // descending scan segments; nil when either crossing is missing or ambiguous.
    // Results saved by app versions ≤ v6.22.0 used a different (buggy) extraction; re-analyse to recompute.
    var hc1omega: Double?    // Tesla — canonical internal unit as of the Oe→Tesla migration
    var hc3omega: Double?    // Tesla — canonical internal unit as of the Oe→Tesla migration

    // V^(3ω)_AHE — primary: window average of (ascending − descending) near H=0.
    // Formula: V3w_AHE = mean(col5 | ascending, |H|<Hwin) − mean(col5 | descending, |H|<Hwin)
    var v3omegaWindow: Double       // V  (primary result)

    // V^(3ω)_AHE — cross-check: high-field linear extrapolation (b⁺ − b⁻) / 2.
    // nil when the loop has no saturated branch to fit (ThreeOmegaLoopExtraction.highField).
    var v3omegaFit: Double?         // V  (cross-check; nil = fit failed)

    /// Set when one of the R_AHE extractions above has no value; nil when all have one, and in results saved without reasons.
    var raheAbsence: RAHEAbsence? = nil

    /// `ThreeOmegaAlgorithm.version` that computed this sweep; nil in results saved before versions were recorded.
    var algorithmVersion: Int? = nil

    /// Stable identity key for series ordering.
    /// Priority:
    ///   1. sourceFilePath (v5.3.6+) — file-level uniqueness, preferred.
    ///   2. sampleID + device + temperatureK — sampleID alone is not unique across devices/temperatures.
    ///   3. device + temperatureK — always present.
    /// Guarantees a non-empty value so reorderable payloads always satisfy the pipeline invariant.
    var stableSourceRef: String {
        if let p = sourceFilePath, !p.isEmpty { return p }
        let tempTag = String(format: "%.1f", temperatureK)
        if let s = sampleID, !s.isEmpty { return "\(s)|\(device)|\(tempTag)K" }
        return "\(device)|\(tempTag)K"
    }

    /// The legacy higher-order storage slot contains the selected harmonic for standard sweeps.
    /// Legacy LVM has no standardInput and always denotes the third harmonic.
    static func signalHarmonic(_ sweeps: [ThreeOmegaFieldSweepResult]) -> Int? {
        let orders = Set(sweeps.map { $0.standardInput?.harmonic ?? 3 })
        return orders.count == 1 ? orders.first : nil
    }

    /// Unified RAHE accessor — hides 1ω/3ω data-source asymmetry.
    /// 1ω: directly from col9 (instrument R). 3ω (or the selected harmonic): derived from V_AHE / iRms.
    /// nil when the requested method gave no value: neither method ever stands in for the other.
    func rahe(harmonic: Int, method: ThreeOmegaV3Method) -> Double? {
        let value: Double?
        switch (harmonic, method) {
        case (1, .highField): value = rahe1omega
        case (1, .window): value = rahe1omegaWA
        case (3, .highField): value = abs(iRms) > 1e-30 ? v3omegaFit.map { $0 / iRms } : nil
        case (3, .window): value = abs(iRms) > 1e-30 ? v3omegaWindow / iRms : nil
        default: value = nil
        }
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    /// Why an R_AHE extraction gave no value, in the words of `ThreeOmegaLoopExtraction`; nil for one that did.
    struct RAHEAbsence: Codable, Hashable, Sendable {
        var hfe1omega: String?
        var wa1omega: String?
        var hfe3omega: String?
        var wa3omega: String?
    }

    /// Why `rahe(harmonic:method:)` has no value; nil when it has one. A result saved without reasons says so.
    func raheAbsenceReason(harmonic: Int, method: ThreeOmegaV3Method) -> String? {
        guard rahe(harmonic: harmonic, method: method) == nil else { return nil }
        let recorded: String? = switch (harmonic, method) {
        case (1, .highField): raheAbsence?.hfe1omega
        case (1, .window): raheAbsence?.wa1omega
        case (_, .highField): raheAbsence?.hfe3omega
        case (_, .window): raheAbsence?.wa3omega
        }
        if let recorded { return recorded }
        if harmonic != 1, abs(iRms) <= 1e-30 { return "no excitation current is recorded" }
        return "this saved result does not record the reason; run the analysis again to see it"
    }
}
