import Foundation
import Accelerate
import SpinLabDomain

// MARK: - ThreeOmegaFitUseCase
//
// Processes one LVM field-sweep file into a ThreeOmegaFieldSweepResult.
// All formulas are annotated for auditability.
//
// Physics reference: docs/architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md

struct ThreeOmegaFitUseCase {

    /// High-field fraction for linear extrapolation (RAHE and HFE intercepts).
    /// Points with |H| > highFrac × Hmax are used for the linear fit.
    var highFrac: Double = 0.70

    /// Minimum points required in high-field region for fit.
    var minHighFieldPoints: Int = 3

    /// High-field fraction for the envelope background-slope algorithm (hysteresis
    /// preprocessing only). Region is |H| >= envelopeHighFrac × Hmax.
    var envelopeHighFrac: Double = 0.80

    /// Midpoint crossings in one scan direction closer than this fraction of Hmax are treated as one
    /// switching transition (averaged); farther apart they are ambiguous and Hc is nil.
    var transitionClusterFraction: Double = 0.05

    /// Number of closest-to-zero field points averaged on each branch for WA extraction.
    var zeroBranchAveragePoints: Int = 3

    /// One field sweep in canonical units, whatever file it came from.
    struct Signals: Sendable {
        var temperatureK: Double
        var device: String
        /// Tesla.
        var field: [Double]
        /// Volt: 1ω in-phase voltage and the in-phase voltage of the analysed harmonic. A sweep that recorded no
        /// 1ω carries NaN here (and in `rHall`): its 1ω results are then missing, never estimated.
        var v1: [Double]
        var vN: [Double]
        /// Ohm: the instrument-calculated Hall resistance, or V1ω / I_rms when the file has none.
        var rHall: [Double]
        var iRms: Double
        /// Hz: excitation frequency when recorded by the source.
        var frequencyHz: Double? = nil
    }

    func process(file: ThreeOmegaLVMFile, deviceOverride: String? = nil) -> ThreeOmegaFieldSweepResult {
        // Raw LVM col0 is Oe (PPMS instrument output). Convert to Tesla once here — the
        // ingestion boundary — so no Oe value ever flows into ThreeOmegaFieldSweepResult.
        // Hc (hc1omega/hc3omega below) is a crossing field derived from this same H array,
        // so it inherits Tesla automatically; no separate conversion needed for it.
        process(signals: Signals(
            temperatureK: file.temperatureK,
            device: deviceOverride ?? file.device,
            field: file.col0.map { UnitBook.convert($0, fromSymbol: MagneticFieldUnit.oersted.symbol, toSymbol: MagneticFieldUnit.tesla.symbol) },
            v1: file.col1, vN: file.col5, rHall: file.col9, iRms: file.iRms
        ))
    }

    /// The single analysis of a sweep: the V1 file path and the standard Dataset path both end here.
    func process(signals: Signals) -> ThreeOmegaFieldSweepResult {
        let H = signals.field
        let iRms = signals.iRms

        // ── Step 1: Raw channels ─────────────────────────────────────────────
        // Keep voltage quantities in volts for scaling-law extraction and convert
        // display/1ω channels to resistance only where that is the physical output.
        let v1raw = signals.v1                // V
        let v3raw = signals.vN                // V
        let rHallRaw = signals.rHall          // Ω, instrument-calculated Hall resistance
        let r1raw = v1raw.map { $0 / iRms }   // Ω
        let r3raw = v3raw.map { $0 / iRms }   // Ω

        // ── Step 2: Common hysteresis preprocessing ──────────────────────────
        // Every downstream branch uses the same prerequisite operation:
        //   raw signal → center/remove DC offset → subtract high-field linear background.
        // After this point, differences between plot/WA/HFE/Hc are extraction choices,
        // not hidden differences in preprocessing.
        // A channel with no finite value (no 1ω recorded) stays all-missing: nothing is fitted from it.
        let missing = [Double](repeating: .nan, count: H.count)
        let has1 = r1raw.contains(where: \.isFinite)
        let hasHall = rHallRaw.contains(where: \.isFinite)
        let r1Corrected = has1 ? _preprocessHysteresisSignal(H: H, values: r1raw, channel: "r1omega") : missing
        let r3Corrected = _preprocessHysteresisSignal(H: H, values: r3raw, channel: "r3omega")
        let v3Corrected = _preprocessHysteresisSignal(H: H, values: v3raw, channel: "v3omega")
        let rHallCorrected = hasHall ? _preprocessHysteresisSignal(H: H, values: rHallRaw, channel: "rHall") : missing

        // ── Step 3: V3w_AHE extraction for scaling ───────────────────────────
        // Both WA and HFE consume the same corrected V3w voltage.
        // WA:  near-zero branch average, polarity-aligned with HFE.
        // HFE: high-field extrapolation (b⁺ − b⁻) / 2 on corrected V3w.
        let v3Window = _windowV3w(H: H, V: v3Corrected) ?? .nan
        let v3Fit    = _fitAHEFromVoltage(H: H, V: v3Corrected)

        // ── Step 4: 1ω AHE and coercive fields ───────────────────────────────
        // RAHE and WA use the same corrected Hall-resistance channel.
        // Hc uses the corrected 1ω/3ω loop shapes.
        let rahe1    = hasHall ? _fitRAHE(H: H, R: rHallCorrected) : nil
        let rahe1WA  = hasHall ? _windowV3w(H: H, V: rHallCorrected) : nil
        let hc1 = has1 ? _fitHc(H: H, R: r1Corrected) : nil
        let hc3 = _fitHc(H: H, R: r3Corrected)

        return ThreeOmegaFieldSweepResult(
            temperatureK: signals.temperatureK,
            device: signals.device,
            hField: H,
            r1omega: r1Corrected,
            r3omega: r3Corrected,
            iRms: iRms,
            frequencyHz: signals.frequencyHz,
            rahe1omega: rahe1,
            rahe1omegaWA: rahe1WA,
            hc1omega: hc1,
            hc3omega: hc3,
            v3omegaWindow: v3Window,
            v3omegaFit: v3Fit
        )
    }

    // MARK: - Drawing support (figures only; never read by a fit)

    /// The two lines the high-field extrapolation fits, for drawing next to the loop. It selects the points exactly as the
    /// HFE value does (`H > highFrac·Hmax` and `H < −highFrac·Hmax`, at least `minHighFieldPoints` each), so the
    /// intercepts are the ones `(b⁺ − b⁻) / 2` is made of. nil when either side has too few points.
    struct HighFieldLines: Sendable, Equatable {
        var positiveSlope: Double
        var positiveIntercept: Double
        var negativeSlope: Double
        var negativeIntercept: Double
    }

    /// The loop as every extraction reads it: centred, with the linear background removed (physics §2).
    func correctedLoop(field: [Double], values: [Double]) -> [Double] {
        _preprocessHysteresisSignal(H: field, values: values, channel: "figure")
    }

    func highFieldLines(field H: [Double], corrected V: [Double]) -> HighFieldLines? {
        guard H.count == V.count, !H.isEmpty, let hMax = H.map({ abs($0) }).max() else { return nil }
        let cut = highFrac * hMax
        var hPos: [Double] = [], vPos: [Double] = [], hNeg: [Double] = [], vNeg: [Double] = []
        for (h, v) in zip(H, V) {
            if h > cut { hPos.append(h); vPos.append(v) }
            if h < -cut { hNeg.append(h); vNeg.append(v) }
        }
        guard hPos.count >= minHighFieldPoints, hNeg.count >= minHighFieldPoints,
              let (kPos, bPos) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: hPos, y: vPos),
              let (kNeg, bNeg) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: hNeg, y: vNeg) else { return nil }
        return HighFieldLines(positiveSlope: kPos, positiveIntercept: bPos, negativeSlope: kNeg, negativeIntercept: bNeg)
    }

    // MARK: - Common preprocessing

    // Shared prerequisite for all hysteresis-derived quantities.
    // Formula: signal_corr(H) = center(signal_raw)(H) − k_avg·H
    // where k_avg is the envelope background slope (see EnvelopeBackgroundSlope).
    private func _preprocessHysteresisSignal(H: [Double], values: [Double], channel: String) -> [Double] {
        _subtractLinearBackground(H: H, R: _center(values), channel: channel)
    }

    // Formula: R_centered = R - (max(R) + min(R)) / 2
    private func _center(_ r: [Double]) -> [Double] {
        guard !r.isEmpty else { return r }
        let lo = r.min()!
        let hi = r.max()!
        let mid = 0.5 * (hi + lo)
        return r.map { $0 - mid }
    }

    // MARK: - Linear background subtraction

    // Returns R with the envelope background slope subtracted.
    // backgroundSlope = 0.5 * (a_high + a_low), fit from the two high-field segments with
    // the largest and smallest raw meanY (see EnvelopeBackgroundSlope). Falls back to the
    // previous branch-sign-only method when fewer than two segments qualify.
    // Formula: R_plot(H) = R(H) - backgroundSlope·H
    private func _subtractLinearBackground(H: [Double], R: [Double], channel: String) -> [Double] {
        EnvelopeBackgroundSlope.apply(
            H: H,
            R: R,
            seriesLabel: channel,
            highFrac: envelopeHighFrac,
            minSegmentPoints: minHighFieldPoints,
            fallbackHighFrac: highFrac,
            fallbackMinHighFieldPoints: minHighFieldPoints
        ).correctedY
    }

    // MARK: - V3w_AHE extraction

    // WA (Window Approximation) method.
    // Splits the scan into the two near-zero branches. Each branch is averaged over
    // the closest zeroBranchAveragePoints points to H=0, not a single point.
    // Polarity convention matches HFE: (positive-state branch − negative-state branch) / 2.
    // For standard +H → −H → +H scans, this reduces to (first branch − second branch) / 2.
    // For standard −H → +H → −H scans, the order is reversed.
    private func _windowV3w(H: [Double], V: [Double]) -> Double? {
        guard H.count == V.count, H.count >= 4 else { return nil }
        let N = H.count

        // Locate zero crossings in scan order (do not sort H).
        var crossings: [Int] = []
        for i in 0..<(N - 1) {
            if (H[i] >= 0) != (H[i + 1] >= 0) { crossings.append(i) }
        }
        guard crossings.count >= 2 else { return nil }
        let iFirst = crossings[0]   // first near-zero branch endpoint
        let iSecond = crossings[1]  // second near-zero branch start

        guard let firstBranchMean = _meanClosestToZero(
            H: H,
            V: V,
            range: 0...(iFirst + 1),
            count: zeroBranchAveragePoints
        ), let secondBranchMean = _meanClosestToZero(
            H: H,
            V: V,
            range: iSecond...(N - 1),
            count: zeroBranchAveragePoints
        ), let initialSign = _firstNonZeroSign(H) else {
            return nil
        }

        // HFE defines polarity as b+ − b−. The first near-zero branch carries the
        // magnetization state set by the initial high-field saturation. Therefore:
        //   initial +H: first branch is +M, second branch is −M.
        //   initial −H: first branch is −M, second branch is +M.
        if initialSign > 0 {
            return 0.5 * (firstBranchMean - secondBranchMean)
        } else {
            return 0.5 * (secondBranchMean - firstBranchMean)
        }
    }

    // Cross-check: high-field linear extrapolation (b⁺ − b⁻) / 2.
    //   b+ = H=0 intercept from linear fit of V3w_xy for H > highFrac·Hmax
    //   b- = H=0 intercept from linear fit of V3w_xy for H < -highFrac·Hmax
    // Operates on the shared preprocessed signal, not raw col5.
    private func _fitAHEFromVoltage(H: [Double], V: [Double]) -> Double? {
        guard H.count == V.count, !H.isEmpty else { return nil }
        let Hmax = H.map { abs($0) }.max()!
        let Hcut = highFrac * Hmax

        var Hpos: [Double] = [], Vpos: [Double] = []
        var Hneg: [Double] = [], Vneg: [Double] = []
        for (h, v) in zip(H, V) {
            if h > Hcut  { Hpos.append(h); Vpos.append(v) }
            if h < -Hcut { Hneg.append(h); Vneg.append(v) }
        }

        guard Hpos.count >= minHighFieldPoints, Hneg.count >= minHighFieldPoints else { return nil }
        guard let (_, bPos) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: Hpos, y: Vpos),
              let (_, bNeg) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: Hneg, y: Vneg) else { return nil }

        return 0.5 * (bPos - bNeg)
    }

    // MARK: - RAHE fitting

    // Formula: RAHE = (b⁺ - b⁻) / 2
    //   b⁺ = intercept at H=0 from linear fit R = k×H + b for H > highFrac × Hmax
    //   b⁻ = intercept at H=0 from linear fit R = k×H + b for H < -highFrac × Hmax
    // Returns nil if insufficient points in either high-field region.
    private func _fitRAHE(H: [Double], R: [Double]) -> Double? {
        guard H.count == R.count, !H.isEmpty else { return nil }
        let Hmax = H.map { abs($0) }.max()!
        let Hcut = highFrac * Hmax

        var Hpos: [Double] = [], Rpos: [Double] = []
        var Hneg: [Double] = [], Rneg: [Double] = []

        for (h, r) in zip(H, R) {
            if h > Hcut  { Hpos.append(h); Rpos.append(r) }
            if h < -Hcut { Hneg.append(h); Rneg.append(r) }
        }

        guard Hpos.count >= minHighFieldPoints, Hneg.count >= minHighFieldPoints else { return nil }

        guard let (_, bPos) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: Hpos, y: Rpos),
              let (_, bNeg) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: Hneg, y: Rneg) else { return nil }

        return 0.5 * (bPos - bNeg)
    }

    // MARK: - Hc fitting

    // Formula: R_mid = (max(R) + min(R)) / 2
    // H_asc  = field where R crosses R_mid on an ascending-field scan segment
    // H_desc = field where R crosses R_mid on a descending-field scan segment
    // Hc = |H_asc − H_desc| / 2   (loop half-width; the two crossings need not have opposite
    // sign, so exchange-biased/offset loops are supported).
    // Crossings are located on adjacent samples in scan order — never after filtering or
    // sorting by field sign — so no interpolation bridges different scan branches.
    // Returns nil (never 0) when either direction has no valid crossing.
    private func _fitHc(H: [Double], R: [Double]) -> Double? {
        Self.fitHc(H: H, R: R, transitionClusterFraction: transitionClusterFraction)
    }

    static func fitHc(
        H: [Double],
        R: [Double],
        transitionClusterFraction: Double = 0.05
    ) -> Double? {
        guard H.count == R.count, H.count >= 4 else { return nil }
        guard let rMax = R.max(), let rMin = R.min(), rMax.isFinite, rMin.isFinite else { return nil }
        let rMid = 0.5 * (rMax + rMin)

        guard let hAsc = _crossingField(
            H: H, R: R, target: rMid, ascending: true,
            transitionClusterFraction: transitionClusterFraction
        ),
        let hDesc = _crossingField(
            H: H, R: R, target: rMid, ascending: false,
            transitionClusterFraction: transitionClusterFraction
        ) else { return nil }

        let hc = 0.5 * abs(hAsc - hDesc)
        return hc.isFinite ? hc : nil
    }

    // MARK: - Private math helpers

    private func _meanClosestToZero(
        H: [Double],
        V: [Double],
        range: ClosedRange<Int>,
        count: Int
    ) -> Double? {
        let targetCount = max(1, count)
        let candidates: [(absH: Double, value: Double)] = range.compactMap { i in
            guard H.indices.contains(i), V.indices.contains(i), H[i].isFinite, V[i].isFinite else {
                return nil
            }
            return (abs(H[i]), V[i])
        }

        let selected = candidates.sorted { $0.absH < $1.absH }.prefix(targetCount)
        guard !selected.isEmpty else { return nil }
        let sum = selected.reduce(0.0) { $0 + $1.value }
        return sum / Double(selected.count)
    }

    private func _firstNonZeroSign(_ H: [Double]) -> Int? {
        for h in H where h.isFinite && abs(h) > 1e-12 {
            return h > 0 ? 1 : -1
        }
        return nil
    }

    // Linear interpolation of the field where R crosses `target`, restricted to adjacent
    // samples whose field step has the requested direction (ascending: ΔH > 0).
    // Samples with ΔH == 0 or non-finite values are skipped. A sample exactly on the target
    // is counted once.
    //
    // Ambiguity policy: crossings within `transitionClusterFraction × Hmax` of each other are
    // one switching transition (noise wiggling across the midpoint) and are averaged. Crossings
    // further apart (e.g. a multi-cycle scan, or a signal that crosses the midpoint at unrelated
    // fields) are ambiguous: returns nil rather than guessing which one is the coercive field.
    private static func _crossingField(
        H: [Double],
        R: [Double],
        target: Double,
        ascending: Bool,
        transitionClusterFraction: Double
    ) -> Double? {
        guard H.count == R.count, H.count >= 2 else { return nil }

        // Seed initial direction from the first non-zero field step so a leading plateau inherits
        // the branch direction. Subsequent plateaus (dH == 0) retain the active branch direction.
        var currentAscending: Bool? = (0..<(H.count - 1)).lazy
            .compactMap { i -> Bool? in
                guard H[i].isFinite, H[i + 1].isFinite else { return nil }
                let d = H[i + 1] - H[i]
                return d == 0 ? nil : (d > 0)
            }
            .first

        var crossings: [Double] = []
        for i in 0..<(H.count - 1) {
            let x1 = H[i], x2 = H[i + 1]
            guard x1.isFinite, x2.isFinite, R[i].isFinite, R[i + 1].isFinite else { continue }
            let dH = x2 - x1
            if dH != 0 {
                currentAscending = (dH > 0)
            }
            guard currentAscending == ascending else { continue }

            let s1 = R[i] - target
            let s2 = R[i + 1] - target
            guard (s1 < 0 && s2 >= 0) || (s1 > 0 && s2 <= 0) else { continue }
            let xc = dH == 0 ? x1 : x1 + (-s1) * dH / (s2 - s1)
            crossings.append(xc)
        }
        guard !crossings.isEmpty else { return nil }

        let hMax = H.filter(\.isFinite).map { abs($0) }.max() ?? 0
        let tolerance = transitionClusterFraction * hMax
        guard _spread(crossings) <= tolerance else {
            return nil
        }
        return crossings.reduce(0, +) / Double(crossings.count)
    }

    private static func _spread(_ values: [Double]) -> Double {
        guard let lo = values.min(), let hi = values.max() else { return 0 }
        return hi - lo
    }
}
