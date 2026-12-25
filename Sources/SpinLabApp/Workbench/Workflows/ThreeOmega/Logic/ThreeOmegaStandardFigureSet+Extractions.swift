import Foundation

/// The extractions a request can ask for: the high-field (HFE) lines of the fit view, R_AHE by HFE and by window average, and
/// Hc, all read from the fit's result of a loop. Nothing here is used to draw or lay out a loop: loop figures exist without
/// it (`ThreeOmegaFigureIndependenceTests` fails when drawing or layout code names an extraction).
extension ThreeOmegaStandardFigureSet {

    /// The extraction of the analysed harmonic: voltage / I_rms, as the fit does.
    static func extract(
        nth vN: [Double], reading: ThreeOmegaStandardReader.Reading, analysis: ThreeOmegaFitUseCase.Analysis,
        result: ThreeOmegaFieldSweepResult, fitter: ThreeOmegaFitUseCase
    ) -> Extraction {
        let s = reading.signals
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        return Extraction(
            lines: ThreeOmegaLoopExtraction.highFieldLines(field: s.field, loop: vN, settings: fitter.extractionSettings).map { scaled($0, by: 1 / s.iRms) },
            raheHFEOhm: finite(result.v3omegaFit).map { $0 / s.iRms },
            raheWAOhm: finite(result.v3omegaWindow).map { $0 / s.iRms },
            // The fit's higher-order slot (`hc3omega`, `r3omega`, `v3omega…`) holds the analysed harmonic n, whichever n it is.
            hcT: finite(result.hc3omega),
            outcomes: analysis.harmonic,
            result: result
        )
    }

    /// The extraction of the 1ω control: the Hall resistance the 1ω extraction reads.
    static func extractControl(
        reading: ThreeOmegaStandardReader.Reading, analysis: ThreeOmegaFitUseCase.Analysis,
        result: ThreeOmegaFieldSweepResult, fitter: ThreeOmegaFitUseCase
    ) -> Extraction {
        let s = reading.signals
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        return Extraction(
            lines: ThreeOmegaLoopExtraction.highFieldLines(field: s.field, loop: fitter.correctedLoop(field: s.field, values: s.rHall), settings: fitter.extractionSettings),
            raheHFEOhm: finite(result.rahe1omega), raheWAOhm: finite(result.rahe1omegaWA), hcT: finite(result.hc1omega), outcomes: analysis.control, result: result
        )
    }

    private static func scaled(_ l: ThreeOmegaLoopExtraction.HighFieldLines, by k: Double) -> ThreeOmegaLoopExtraction.HighFieldLines {
        .init(positiveSlope: l.positiveSlope * k, positiveIntercept: l.positiveIntercept * k,
              negativeSlope: l.negativeSlope * k, negativeIntercept: l.negativeIntercept * k)
    }

    /// Whether every sweep has a high-field extrapolation (the fit view needs one for each).
    static func hasFit(_ sweeps: [Sweep]) -> Bool { sweeps.allSatisfy { $0.extraction?.hasFit == true } }

    static func devicesWithoutFit(_ sweeps: [Sweep]) -> [String] {
        Array(Set(sweeps.filter { $0.extraction?.hasFit != true }.map { "\(deviceLabel($0.device)) (\($0.extraction?.hfeReason ?? "not extracted"))" }))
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
            if extraction.raheHFEOhm == nil { out.append("\(s.datasetID): R_AHE(\(s.harmonic)ω) by HFE does not exist (\(extraction.hfeReason)); the window average is not used in its place") }
            if extraction.hcT == nil { out.append("\(s.datasetID): Hc(\(s.harmonic)ω) does not exist (no single midpoint crossing in each field direction)") }
            return out
        }
    }
}
