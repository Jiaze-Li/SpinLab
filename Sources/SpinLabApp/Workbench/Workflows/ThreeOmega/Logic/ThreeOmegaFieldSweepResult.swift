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

    /// Extracted RAHE value paired with the method that actually produced it.
    struct ExtractedRAHE: Sendable, Hashable {
        let value: Double
        let actualMethod: ThreeOmegaV3Method
        let isFallback: Bool
    }

    /// Unified RAHE accessor with explicit method provenance.
    /// When `allowFallback` is `false`, 3ω/2ω `.highField` returns `nil` if `v3omegaFit` is missing
    /// instead of silently falling back to `v3omegaWindow`.
    func raheExtraction(
        harmonic: Int,
        method: ThreeOmegaV3Method,
        allowFallback: Bool = true
    ) -> ExtractedRAHE? {
        switch (harmonic, method) {
        case (1, .highField):
            guard let v = rahe1omega, v.isFinite else { return nil }
            return ExtractedRAHE(value: v, actualMethod: .highField, isFallback: false)
        case (1, .window):
            guard let v = rahe1omegaWA, v.isFinite else { return nil }
            return ExtractedRAHE(value: v, actualMethod: .window, isFallback: false)
        case (3, .highField):
            guard abs(iRms) > 1e-30 else { return nil }
            if let fit = v3omegaFit, fit.isFinite {
                return ExtractedRAHE(value: fit / iRms, actualMethod: .highField, isFallback: false)
            }
            if allowFallback, v3omegaWindow.isFinite {
                return ExtractedRAHE(value: v3omegaWindow / iRms, actualMethod: .window, isFallback: true)
            }
            return nil
        case (3, .window):
            guard abs(iRms) > 1e-30, v3omegaWindow.isFinite else { return nil }
            return ExtractedRAHE(value: v3omegaWindow / iRms, actualMethod: .window, isFallback: false)
        default:
            return nil
        }
    }

    /// Unified RAHE accessor — hides 1ω/3ω data-source asymmetry.
    /// 1ω: directly from col9 (instrument R). 3ω: derived from V_AHE / iRms.
    /// 3ω/2ω `.highField` returns `nil` when the high-field fit failed: no window-average
    /// substitution, the same as the sample comparison and the screening overview.
    func rahe(harmonic: Int, method: ThreeOmegaV3Method) -> Double? {
        raheExtraction(harmonic: harmonic, method: method, allowFallback: false)?.value
    }
}
