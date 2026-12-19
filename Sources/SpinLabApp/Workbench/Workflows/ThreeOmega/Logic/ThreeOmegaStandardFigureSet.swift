import CryptoKit
import Foundation
import SpinLabDomain

/// #666 part B: the complete standard figure set of 3ω measurements, and the list of what could not be drawn, from
/// Datasets that were already read. Page-independent: no file, no Library, no window; the caller reads the Datasets
/// (`ThreeOmegaStandardFigureRun`) and draws what this returns with the shared render pipeline.
///
/// For one Sample, every temperature and every harmonic of the standard set (1ω, 2ω, 3ω), the 0° device is drawn
/// against each other device: raw, processed (centred, linear background removed) and fit (the high-field
/// extrapolation lines), both field directions overlaid. R_AHE and Hc against temperature follow per Sample and
/// harmonic, through `ThreeOmegaSampleComparison`. Nothing is averaged, dropped or replaced: repeated sweeps are all
/// drawn and counted, a missing HFE stays missing, and no device other than the one at exactly 0° is a reference.
///
/// `coverage` has one row for every Sample × temperature × harmonic × device other than 0°, so a combination that
/// was not drawn says why (`ThreeOmegaStandardFigureSet+Coverage.swift`).
enum ThreeOmegaStandardFigureSet {
    typealias C = ThreeOmegaStandardFigureContract

    /// The harmonics every Sample is accounted for.
    static let standardHarmonics = [1, 2, 3]

    enum View: String, CaseIterable, Sendable {
        case raw, processed, fit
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
        /// Centred, with the linear background removed: what every extraction reads.
        var processed: [Double]
        /// The two high-field lines in ohm; nil when the high-field fit does not exist.
        var lines: ThreeOmegaFitUseCase.HighFieldLines?
        var raheHFEOhm: Double?
        var raheWAOhm: Double?
        var hcT: Double?
        var warnings: [String]
        /// The sweep as the Sample comparison reads it.
        var result: ThreeOmegaFieldSweepResult

        var hasFit: Bool { lines != nil && raheHFEOhm != nil }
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
            return outcomes[harmonic] ?? .missingHarmonic("the Dataset has no \(harmonic)ω signal")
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

    /// Size of every figure: logical points and the pixel density (kept modest: the figures go to a web repository).
    static let canvasWidth = 800
    static let canvasHeight = 560
    static let pixelScale = 1.0

    // MARK: Building a Sweep

    /// The loops of one reading: the analysed harmonic and, when the Dataset records it, the 1ω control.
    static func sweeps(
        reading: ThreeOmegaStandardReader.Reading, result: ThreeOmegaFieldSweepResult, revision: Int,
        fitter: ThreeOmegaFitUseCase = ThreeOmegaFitUseCase()
    ) -> [Int: Sweep] {
        let s = reading.signals
        let n = reading.input.harmonic
        var attached = result
        attached.standardInput = reading.input
        attached.sourceFilePath = reading.input.datasetID
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        func base(_ harmonic: Int, raw: [Double], processed: [Double], lines: ThreeOmegaFitUseCase.HighFieldLines?) -> Sweep {
            Sweep(
                datasetID: reading.input.datasetID, revision: revision, device: s.device, harmonic: harmonic, temperatureK: s.temperatureK,
                currentRmsA: s.iRms, frequencyHz: s.frequencyHz, field: s.field, raw: raw, processed: processed, lines: lines,
                raheHFEOhm: nil, raheWAOhm: nil, hcT: nil, warnings: reading.warnings, result: attached
            )
        }
        var out: [Int: Sweep] = [:]
        // The analysed harmonic: voltage / I_rms, as the fit does.
        let vN = fitter.correctedLoop(field: s.field, values: s.vN)
        var nth = base(n, raw: s.vN.map { $0 / s.iRms }, processed: vN.map { $0 / s.iRms }, lines: nil)
        nth.lines = fitter.highFieldLines(field: s.field, corrected: vN).map { scaled($0, by: 1 / s.iRms) }
        nth.raheHFEOhm = finite(result.v3omegaFit).map { $0 / s.iRms }
        nth.raheWAOhm = finite(result.v3omegaWindow).map { $0 / s.iRms }
        // The fit's higher-order slot (`hc3omega`, `r3omega`, `v3omega…`) holds the analysed harmonic n, whichever n it is.
        nth.hcT = finite(result.hc3omega)
        out[n] = nth
        // The 1ω control: the Hall resistance the 1ω extraction reads.
        if s.rHall.contains(where: \.isFinite) {
            let r1 = fitter.correctedLoop(field: s.field, values: s.rHall)
            var first = base(1, raw: s.rHall, processed: r1, lines: fitter.highFieldLines(field: s.field, corrected: r1))
            first.raheHFEOhm = finite(result.rahe1omega)
            first.raheWAOhm = finite(result.rahe1omegaWA)
            first.hcT = finite(result.hc1omega)
            out[1] = first
        }
        return out
    }

    private static func scaled(_ l: ThreeOmegaFitUseCase.HighFieldLines, by k: Double) -> ThreeOmegaFitUseCase.HighFieldLines {
        .init(positiveSlope: l.positiveSlope * k, positiveIntercept: l.positiveIntercept * k,
              negativeSlope: l.negativeSlope * k, negativeIntercept: l.negativeIntercept * k)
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
