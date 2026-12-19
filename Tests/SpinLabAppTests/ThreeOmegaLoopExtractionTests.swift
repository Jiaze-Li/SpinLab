import Foundation
import Testing
@testable import SpinLabApp

/// HFE, WA and Hc as three separate numerical tools (#666). Synthetic loops only.
@Suite("3ω loop extraction tools")
struct ThreeOmegaLoopExtractionTests {

    /// A deterministic hysteresis loop scanned +Hmax → −Hmax → +Hmax: tanh switching at ±hc, a linear background, an offset and
    /// a small fixed wiggle, so that no value is a round number.
    static func loop(points: Int, hMax: Double, hc: Double, amp: Double, slope: Double, offset: Double, seed: Double) -> (field: [Double], values: [Double]) {
        var field: [Double] = [], values: [Double] = []
        let n = max(points, 4)
        for i in 0..<(2 * n + 1) {
            let t = Double(i) / Double(n)
            let h = i <= n ? hMax * (1 - 2 * t) : hMax * (-1 + 2 * (t - 1))
            let descending = i <= n
            let m = tanh(((descending ? h + hc : h - hc)) / (0.15 * hMax))
            field.append(h)
            values.append(amp * m + slope * h + offset + 1e-3 * amp * sin(seed + 37 * Double(i)))
        }
        return (field, values)
    }

    static func signals(points: Int, hMax: Double = 3, hc: Double = 0.4, with1ω: Bool = true, seed: Double = 1) -> ThreeOmegaFitUseCase.Signals {
        let a = loop(points: points, hMax: hMax, hc: hc, amp: 2e-5, slope: 3e-6, offset: 4e-6, seed: seed)
        let b = loop(points: points, hMax: hMax, hc: hc * 1.3, amp: 7e-3, slope: -1e-4, offset: 1e-3, seed: seed + 2)
        return ThreeOmegaFitUseCase.Signals(
            temperatureK: 30, device: "0deg", field: a.field,
            v1: with1ω ? b.values : a.field.map { _ in .nan }, vN: a.values,
            rHall: with1ω ? b.values.map { $0 / 2e-3 } : a.field.map { _ in .nan }, iRms: 2e-3
        )
    }

    typealias X = ThreeOmegaLoopExtraction

    /// Numbers the Workbench's combined calculation gave for these synthetic loops before it called the three tools; the tools
    /// must give the same numbers to the last digit (a changed number is a defect).
    static let golden: [(name: String, signals: ThreeOmegaFitUseCase.Signals, rahe1: Double?, rahe1WA: Double?, hc1: Double?, hc3: Double?, window: Double, fit: Double?)] = [
        ("A", signals(points: 60), 3.4857627195771714, 2.8383449070435671, 0.52110030317269929, 0.40022803566334947, 1.3972938153247776e-05, 1.997022373754534e-05),
        ("B", signals(points: 6, hMax: 1), nil, 3.3198102437144761, 0.51127713069906044, 0.41994466583832418, 1.6036092038488559e-05, nil),
        ("C", signals(points: 40, hc: 0.9, with1ω: false, seed: 5), nil, nil, nil, 0.89891051871245042, 1.9167323977790519e-05, 1.9862120389545237e-05),
    ]

    @Test("The Workbench's combined calculation gives the numbers it gave before, and its numbers are the tools' numbers")
    func combinedCalculationIsUnchanged() {
        for g in Self.golden {
            let analysis = ThreeOmegaFitUseCase().analyse(signals: g.signals)
            let r = analysis.result
            #expect(r.rahe1omega == g.rahe1 && r.rahe1omegaWA == g.rahe1WA && r.hc1omega == g.hc1 && r.hc3omega == g.hc3, "\(g.name)")
            #expect(r.v3omegaWindow == g.window && r.v3omegaFit == g.fit, "\(g.name)")
            #expect(ThreeOmegaFitUseCase().process(signals: g.signals).rahe1omega == r.rahe1omega)
            // The result holds exactly what the tools say, and a tool without a value says why.
            #expect(analysis.control.hfe.value == r.rahe1omega && analysis.control.wa.value == r.rahe1omegaWA && analysis.control.hc.value == r.hc1omega)
            #expect(analysis.harmonic.hfe.value == r.v3omegaFit && analysis.harmonic.hc.value == r.hc3omega)
            #expect((analysis.harmonic.hfe.reason != nil) == (g.fit == nil) && (analysis.control.hfe.reason != nil) == (g.rahe1 == nil))
        }
    }

    @Test("Each tool runs alone on a plain loop; HFE never stands in for WA or the reverse")
    func toolsAreIndependent() {
        let s = Self.signals(points: 6, hMax: 1)
        let fitter = ThreeOmegaFitUseCase()
        let loop = fitter.correctedLoop(field: s.field, values: s.vN)
        // Too few high-field points: HFE has no value and says so; WA and Hc, run on the same loop, still have theirs.
        let hfe = X.highField(field: s.field, loop: loop)
        #expect(hfe.value == nil && hfe.reason?.contains("too few high-field points") == true)
        #expect(X.windowAverage(field: s.field, loop: loop).value != nil)
        #expect(X.coerciveField(field: s.field, loop: loop).value != nil)
        // A loop with a zero crossing only once has no WA, and HFE is not offered in its place.
        let up: [Double] = (0...40).map { -3 + 0.15 * Double($0) }
        let wa = X.windowAverage(field: up, loop: up)
        #expect(wa.value == nil && wa.reason?.contains("fewer than twice") == true)
        #expect(X.highField(field: up, loop: up).value != nil)
        // Fewer than four points, and a flat loop: Hc says why.
        #expect(X.coerciveField(field: [1, 0, -1], loop: [1, 0, -1]).reason?.contains("fewer than 4") == true)
        #expect(X.coerciveField(field: [3, 1, -1, -3, -1, 1, 3], loop: [1, 1, 1, 1, 1, 1, 1]).reason?.contains("no midpoint crossing") == true)
    }

    @Test("Hc: crossings that are far apart are ambiguous, not guessed; a hand-computed loop gives the hand-computed values")
    func coerciveFieldAndHandComputedValues() {
        // Ideal square loop: R = +1 above +hc on the way up, −1 below −hc on the way down, scanned +3 → −3 → +3.
        let field: [Double] = [3, 2, 1, 0, -1, -2, -3, -2, -1, 0, 1, 2, 3]
        let loop:  [Double] = [1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1, 1, 1]
        // Descending crossing between 0 and −1 (midpoint 0, at −0.5); ascending between 1 and 2 (at 1.5): Hc = |1.5 − (−0.5)| / 2 = 1.
        #expect(X.coerciveField(field: field, loop: loop).value == 1)
        // A loop with one point per side beyond the cut has no HFE, and says so.
        #expect(X.highField(field: field, loop: loop).reason?.contains("too few high-field points") == true)
        // Two far-apart ascending crossings: more than one switching transition, so no Hc.
        let twice: [Double] = [3, 2, 1, 0, -1, -2, -3, -2, -1, 0, 1, 2, 3, 2, 1, 0, -1]
        let wiggle: [Double] = [1, 1, 1, 1, -1, -1, -1, 1, 1, -1, -1, 1, 1, 1, 1, 1, -1]
        #expect(X.coerciveField(field: twice, loop: wiggle).reason?.contains("more than one midpoint crossing") == true)
    }
}
