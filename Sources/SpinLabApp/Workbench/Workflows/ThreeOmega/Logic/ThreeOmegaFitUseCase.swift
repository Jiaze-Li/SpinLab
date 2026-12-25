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
    /// Points with |H| > highFrac × Hmax on the way back from the largest field are used for the linear fit.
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
        /// Volt: 1ω in-phase voltage and the signal of the analysed harmonic (Y for 2ω, else X). A sweep that recorded no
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
    func process(signals: Signals) -> ThreeOmegaFieldSweepResult { analyse(signals: signals).result }

    /// What `analyse` gives: the stored result, and the three extractions behind its numbers with the reason of each one that
    /// does not exist.
    struct Analysis: Sendable {
        var result: ThreeOmegaFieldSweepResult
        /// The analysed harmonic: HFE and WA of the corrected voltage (volt), Hc of the corrected resistance loop (tesla).
        var harmonic: ThreeOmegaLoopExtraction.Extracted
        /// The 1ω control: HFE and WA of the corrected Hall resistance (ohm), Hc of the corrected 1ω loop (tesla).
        var control: ThreeOmegaLoopExtraction.Extracted
    }

    /// The extraction choices of this fit, as the tools take them.
    var extractionSettings: ThreeOmegaLoopExtraction.Settings {
        .init(highFrac: highFrac, minHighFieldPoints: minHighFieldPoints, transitionClusterFraction: transitionClusterFraction,
              zeroBranchAveragePoints: zeroBranchAveragePoints)
    }

    func analyse(signals: Signals) -> Analysis {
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

        // ── Step 3: the extractions ──────────────────────────────────────────
        // Each one is its own tool (`ThreeOmegaLoopExtraction`); this is only where the Workbench's combined calculation calls
        // them. WA and HFE of the analysed harmonic read the same corrected V3w voltage, WA and HFE of the 1ω control the same
        // corrected Hall resistance, and Hc the corrected 1ω / analysed-harmonic loop shapes.
        let tools = extractionSettings
        let noHall = ThreeOmegaLoopExtraction.Outcome.absent("the Dataset records no 1ω Hall resistance")
        let no1 = ThreeOmegaLoopExtraction.Outcome.absent("the Dataset records no 1ω signal")
        let harmonic = ThreeOmegaLoopExtraction.Extracted(
            hfe: ThreeOmegaLoopExtraction.highField(field: H, loop: v3Corrected, settings: tools),
            wa: ThreeOmegaLoopExtraction.windowAverage(field: H, loop: v3Corrected, settings: tools),
            hc: ThreeOmegaLoopExtraction.coerciveField(field: H, loop: r3Corrected, settings: tools)
        )
        let control = ThreeOmegaLoopExtraction.Extracted(
            hfe: hasHall ? ThreeOmegaLoopExtraction.highField(field: H, loop: rHallCorrected, settings: tools) : noHall,
            wa: hasHall ? ThreeOmegaLoopExtraction.windowAverage(field: H, loop: rHallCorrected, settings: tools) : noHall,
            hc: has1 ? ThreeOmegaLoopExtraction.coerciveField(field: H, loop: r1Corrected, settings: tools) : no1
        )

        let result = ThreeOmegaFieldSweepResult(
            temperatureK: signals.temperatureK,
            device: signals.device,
            hField: H,
            r1omega: r1Corrected,
            r3omega: r3Corrected,
            iRms: iRms,
            frequencyHz: signals.frequencyHz,
            rahe1omega: control.hfe.value,
            rahe1omegaWA: control.wa.value,
            hc1omega: control.hc.value,
            hc3omega: harmonic.hc.value,
            v3omegaWindow: harmonic.wa.value ?? .nan,
            v3omegaFit: harmonic.hfe.value,
            raheAbsence: [control.hfe, control.wa, harmonic.hfe, harmonic.wa].allSatisfy { $0.reason == nil } ? nil : .init(
                hfe1omega: control.hfe.reason, wa1omega: control.wa.reason,
                hfe3omega: harmonic.hfe.reason, wa3omega: harmonic.wa.reason
            ),
            algorithmVersion: ThreeOmegaAlgorithm.version
        )
        return Analysis(result: result, harmonic: harmonic, control: control)
    }

    /// The loop as every extraction reads it: centred, with the linear background removed (physics §2).
    func correctedLoop(field: [Double], values: [Double]) -> [Double] {
        _preprocessHysteresisSignal(H: field, values: values, channel: "figure")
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
}
