import Foundation

/// The extractions a request can ask for: the high-field (HFE) lines of the fit view, R_AHE by HFE and by window average, and
/// Hc, all read from the fit's result of a loop. Nothing here is used to draw or lay out a loop: loop figures exist without
/// it (`ThreeOmegaFigureIndependenceTests` fails when drawing or layout code names an extraction).
extension ThreeOmegaStandardFigureSet {

    /// The extraction of the analysed harmonic: voltage / I_rms, as the fit does.
    static func extract(
        nth vN: [Double], reading: ThreeOmegaStandardReader.Reading, result: ThreeOmegaFieldSweepResult, fitter: ThreeOmegaFitUseCase
    ) -> Extraction {
        let s = reading.signals
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        return Extraction(
            lines: fitter.highFieldLines(field: s.field, corrected: vN).map { scaled($0, by: 1 / s.iRms) },
            raheHFEOhm: finite(result.v3omegaFit).map { $0 / s.iRms },
            raheWAOhm: finite(result.v3omegaWindow).map { $0 / s.iRms },
            // The fit's higher-order slot (`hc3omega`, `r3omega`, `v3omega…`) holds the analysed harmonic n, whichever n it is.
            hcT: finite(result.hc3omega),
            result: result
        )
    }

    /// The extraction of the 1ω control: the Hall resistance the 1ω extraction reads.
    static func extractControl(
        reading: ThreeOmegaStandardReader.Reading, result: ThreeOmegaFieldSweepResult, fitter: ThreeOmegaFitUseCase
    ) -> Extraction {
        let s = reading.signals
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        return Extraction(
            lines: fitter.highFieldLines(field: s.field, corrected: fitter.correctedLoop(field: s.field, values: s.rHall)),
            raheHFEOhm: finite(result.rahe1omega), raheWAOhm: finite(result.rahe1omegaWA), hcT: finite(result.hc1omega), result: result
        )
    }

    private static func scaled(_ l: ThreeOmegaFitUseCase.HighFieldLines, by k: Double) -> ThreeOmegaFitUseCase.HighFieldLines {
        .init(positiveSlope: l.positiveSlope * k, positiveIntercept: l.positiveIntercept * k,
              negativeSlope: l.negativeSlope * k, negativeIntercept: l.negativeIntercept * k)
    }

    /// The HFE lines of one sweep as extra lines of a figure (from the field where the fit starts to zero field: the
    /// intercepts are what is extrapolated), and their curve records. Empty when the sweep has no high-field fit.
    static func hfeLines(of sweep: Sweep, name: String, slot: Int) -> (lines: [ThreeOmegaLoopDrawing.Line], curves: [C.Curve]) {
        guard let lines = sweep.extraction?.lines, let hMax = sweep.field.max(), let hMin = sweep.field.min() else { return ([], []) }
        let positive = [0, hMax], negative = [hMin, 0]
        let yPositive = positive.map { lines.positiveSlope * $0 + lines.positiveIntercept }
        let yNegative = negative.map { lines.negativeSlope * $0 + lines.negativeIntercept }
        let line = ThreeOmegaLoopDrawing.Line(
            label: "\(name) HFE", field: positive + [.nan] + negative, values: yPositive + [.nan] + yNegative, sourceRef: sweep.datasetID,
            colorSlot: slot, lineWidth: 1.2
        )
        func curve(_ branch: String, _ x: [Double], _ y: [Double]) -> C.Curve {
            C.Curve(role: "hfe", label: "\(name) HFE", device: sweep.device, datasetID: sweep.datasetID, revision: sweep.revision,
                    branch: branch, run: nil, x: x, y: y)
        }
        return ([line], [curve("positive", positive, yPositive), curve("negative", negative, yNegative)])
    }

    /// Whether every sweep has a high-field extrapolation (the fit view needs one for each).
    static func hasFit(_ sweeps: [Sweep]) -> Bool { sweeps.allSatisfy { $0.extraction?.hasFit == true } }

    static func devicesWithoutFit(_ sweeps: [Sweep]) -> [String] {
        Array(Set(sweeps.filter { $0.extraction?.hasFit != true }.map { deviceLabel($0.device) }))
    }

    static func sweepFacts(_ s: Sweep) -> C.SweepFacts {
        C.SweepFacts(
            datasetID: s.datasetID, revision: s.revision, device: s.device, temperatureK: s.temperatureK, currentRmsA: s.currentRmsA,
            frequencyHz: s.frequencyHz, raheHFEOhm: s.extraction?.raheHFEOhm, raheWAOhm: s.extraction?.raheWAOhm, hcT: s.extraction?.hcT,
            warnings: s.warnings
        )
    }

    /// What does not exist for a sweep whose extraction was run (never filled in by the window average).
    static func absentNotes(_ sweeps: [Sweep]) -> [String] {
        sweeps.flatMap { s -> [String] in
            guard let extraction = s.extraction else { return [] }
            var out: [String] = []
            if extraction.raheHFEOhm == nil { out.append("\(s.datasetID): R_AHE(\(s.harmonic)ω) by HFE does not exist (too few high-field points); the window average is not used in its place") }
            if extraction.hcT == nil { out.append("\(s.datasetID): Hc(\(s.harmonic)ω) does not exist (no single midpoint crossing in each field direction)") }
            return out
        }
    }
}
