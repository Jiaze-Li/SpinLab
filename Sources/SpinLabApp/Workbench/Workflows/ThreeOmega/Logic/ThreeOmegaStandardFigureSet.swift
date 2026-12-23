import CryptoKit
import Foundation
import SpinLabDomain

/// #666 part B: the batch figures of 3ω measurements, and the list of what could not be drawn, from Datasets that were
/// already read. Page-independent: no file, no Library, no window; the caller reads the Datasets
/// (`ThreeOmegaStandardFigureRun`) and draws what this returns with the shared render pipeline.
///
/// This type is the thin caller that joins four independent steps: `ThreeOmegaStandardFigureSet+Coverage.swift` groups the
/// loops (every device of a Sample at one temperature, harmonic and excitation condition) and says why a combination is not
/// drawn, `ThreeOmegaStandardFigureSet+Layout.swift` orders, labels and colours one group, `ThreeOmegaLoopDrawing` turns the
/// lines into series, and the render pipeline draws them. Loops need no HFE, WA, Hc or fit; those are
/// `ThreeOmegaStandardFigureSet+Extractions.swift`, `ThreeOmegaStandardFitView.swift` and `+VersusTemperature.swift`, run only when the request asks for them.
///
/// Nothing is averaged, dropped or replaced: repeated sweeps are all drawn and counted, and no temperature is interpolated.
enum ThreeOmegaStandardFigureSet {
    typealias C = ThreeOmegaStandardFigureContract

    /// The harmonics every Sample is accounted for.
    static let standardHarmonics = [1, 2, 3]

    enum View: String, CaseIterable, Sendable {
        /// The loops as recorded.
        case raw
        /// Centred, linear background removed: the default.
        case processed
        /// Processed, plus the high-field lines of the HFE extraction (on request).
        case fit
    }

    /// What a request asks for. The default is the processed loops and nothing else.
    struct Request: Sendable {
        var views: [View] = [.processed]
        /// R_AHE(T) and Hc(T) per Sample and harmonic (on request).
        var versusTemperature = false
        /// Vertical offset between the loops of a figure as a fraction of the tallest loop (`SeriesVisualPlanner`); nil = overlaid.
        var offsetGapFraction: Double?
        /// True when any figure needs the extractions (fit, R_AHE or Hc); loops alone never do.
        var needsExtractions: Bool { views.contains(.fit) || versusTemperature }
    }

    /// The numbers one extraction run gives for a loop; absent unless the request asked for them.
    struct Extraction: Sendable {
        /// The two high-field lines in ohm; nil when the high-field fit does not exist.
        var lines: ThreeOmegaLoopExtraction.HighFieldLines?
        var raheHFEOhm: Double?
        var raheWAOhm: Double?
        var hcT: Double?
        /// What each of the three tools gave for this loop, in the unit of the loop it read, with the reason of each one that
        /// does not exist.
        var outcomes: ThreeOmegaLoopExtraction.Extracted
        /// The sweep as the Sample comparison reads it.
        var result: ThreeOmegaFieldSweepResult

        var hasFit: Bool { lines != nil && raheHFEOhm != nil }
        /// Why the analysed loop has no HFE.
        var hfeReason: String { outcomes.hfe.reason ?? "no finite value" }
    }

    /// One Dataset's loop at one harmonic, in the units of the figure (ohm, tesla).
    struct Sweep: Sendable {
        var datasetID: String
        var revision: Int
        var device: String
        var harmonic: Int
        var temperatureK: Double
        var currentRmsA: Double
        var frequencyHz: Double?
        var field: [Double]
        /// The signal as recorded (divided by I_rms for a voltage).
        var raw: [Double]
        /// Centred, with the linear background removed.
        var processed: [Double]
        var warnings: [String]
        var extraction: Extraction?
        // Original transverse voltage on this sweep's retained rows. Never used for fitting.
        var reportVolts: [Double]? = nil
    }

    /// What reading one Dataset at one harmonic came to.
    enum Outcome: Sendable {
        case sweep(Sweep)
        /// The Dataset records no such signal (or cannot be read at it without another).
        case missingHarmonic(String)
        /// Two columns could be the signal; none is picked (#398).
        case ambiguous(String)
        case readFailure(String)

        var sweep: Sweep? { if case let .sweep(s) = self { return s } else { return nil } }
    }

    /// One selected Dataset: its place (Sample, device, temperature) as far as it is known, and what each harmonic gave.
    struct DatasetRead: Sendable {
        var datasetID: String
        var sampleUID: String
        /// Normalised device name; nil when the Dataset names none.
        var device: String?
        /// Known from the data, or from the confirmed conditions when the data could not be read.
        var temperatureK: Double?
        var outcomes: [Int: Outcome] = [:]
        /// Set when the Dataset could not be read at all; every harmonic is then a read failure.
        var failure: String?

        func outcome(_ harmonic: Int) -> Outcome {
            if let failure { return .readFailure(failure) }
            return outcomes[harmonic] ?? .missingHarmonic("the Dataset has no \(SignalComponent.signalName(harmonic: harmonic)) signal")
        }
    }

    /// A figure to draw: its record, what it shows and the field range its Sample's figures share.
    struct Spec: Sendable {
        var figure: C.Figure
        var payload: WorkbenchPlotPayload
        var data: C.FigureData
        /// The Sample's field axis range in the figure's display unit.
        var fieldRange: ClosedRange<Double>
    }

    struct Output: Sendable {
        var figures: [Spec] = []
        var coverage: [C.CoverageRow] = []
        var notes: [String] = []
    }

    /// Size of every figure: logical points and the pixel density (the figures go to a web repository).
    static let canvasWidth = 800
    static let canvasHeight = 560
    static let pixelScale = 1.0

    // MARK: Building a Sweep

    /// The loops of one reading: the analysed harmonic and, when the Dataset records it, the 1ω control. Only background
    /// removal is applied; `extraction` (the fit's result of this reading) is attached when the caller asked for one.
    static func sweeps(
        reading: ThreeOmegaStandardReader.Reading, revision: Int, extraction: ThreeOmegaFitUseCase.Analysis? = nil,
        fitter: ThreeOmegaFitUseCase = ThreeOmegaFitUseCase()
    ) -> [Int: Sweep] {
        let s = reading.signals
        let n = reading.input.harmonic
        func base(_ harmonic: Int, raw: [Double], processed: [Double]) -> Sweep {
            Sweep(
                datasetID: reading.input.datasetID, revision: revision, device: s.device, harmonic: harmonic, temperatureK: s.temperatureK,
                currentRmsA: s.iRms, frequencyHz: s.frequencyHz, field: s.field, raw: raw, processed: processed, warnings: reading.warnings,
                reportVolts: harmonic == 1 ? s.v1 : s.vN
            )
        }
        var out: [Int: Sweep] = [:]
        // The analysed harmonic: voltage / I_rms.
        let vN = fitter.correctedLoop(field: s.field, values: s.vN)
        var nth = base(n, raw: s.vN.map { $0 / s.iRms }, processed: vN.map { $0 / s.iRms })
        out[n] = nth
        // The 1ω control: the Hall resistance.
        var first: Sweep?
        if s.rHall.contains(where: \.isFinite) {
            first = base(1, raw: s.rHall, processed: fitter.correctedLoop(field: s.field, values: s.rHall))
            out[1] = first
        }
        if let analysis = extraction {
            var attached = analysis.result
            attached.standardInput = reading.input
            attached.sourceFilePath = reading.input.datasetID
            nth.extraction = extract(nth: vN, reading: reading, analysis: analysis, result: attached, fitter: fitter)
            out[n] = nth
            if var control = first {
                control.extraction = extractControl(reading: reading, analysis: analysis, result: attached, fitter: fitter)
                out[1] = control
            }
        }
        return out
    }

    // MARK: Field direction

    /// The indices of each field direction's contiguous runs, in scan order. A run includes the point it ends on, so a
    /// turning point belongs to both directions and the two branches meet. A plateau keeps the direction it was in.
    static func branches(field h: [Double]) -> (up: [[Int]], down: [[Int]]) {
        guard h.count >= 2 else { return ([], []) }
        var direction: [Bool?] = Array(repeating: nil, count: h.count - 1)
        for i in 0..<(h.count - 1) {
            let step = h[i + 1] - h[i]
            direction[i] = step > 0 ? true : step < 0 ? false : nil
        }
        var last = direction.compactMap { $0 }.first
        for i in direction.indices {
            if let d = direction[i] { last = d } else { direction[i] = last }
        }
        var up: [[Int]] = [], down: [[Int]] = []
        var start = 0
        for i in 1...direction.count {
            if i == direction.count || direction[i] != direction[start] {
                let run = Array(start...i)
                if direction[start] == true { up.append(run) } else if direction[start] == false { down.append(run) }
                start = i
            }
        }
        return (up, down)
    }

    // MARK: Names

    static func angle(of device: String) -> Double? { ThreeOmegaDeviceAngleParser.parseDegrees(device) }

    static func isZeroDegrees(_ device: String) -> Bool { angle(of: device) == 0 }

    static func degreeText(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(value) }

    /// `30deg` is shown as `30°`; any other name as it is.
    static func deviceLabel(_ device: String) -> String {
        if let a = angle(of: device), device == degreeText(a) + "deg" { return degreeText(a) + "°" }
        return device
    }

    static func temperatureText(_ kelvin: Double) -> String { String(format: "%g K", (kelvin * 100).rounded() / 100) }

    static func figureID(_ parts: [String]) -> String {
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1f}").utf8))
        return "fig_" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
}
