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

    /// WA and Hc: numbers the Workbench's combined calculation gave for these synthetic loops before it called the three tools;
    /// the tools must give the same numbers to the last digit (a changed number is a defect). HFE (`rahe1`, `fit`): numbers of
    /// a separate NumPy implementation of the saturated-branch fit (#804), so they agree to rounding only.
    static let golden: [(name: String, signals: ThreeOmegaFitUseCase.Signals, rahe1: Double?, rahe1WA: Double?, hc1: Double?, hc3: Double?, window: Double, fit: Double?)] = [
        ("A", signals(points: 60), 3.4882654373127364, 2.8383449070435671, 0.52110030317269929, 0.40022803566334947, 1.3972938153247776e-05, 2.004926784992434e-05),
        ("B", signals(points: 6, hMax: 1), nil, 3.3198102437144761, 0.51127713069906044, 0.41994466583832418, 1.6036092038488559e-05, nil),
        ("C", signals(points: 40, hc: 0.9, with1ω: false, seed: 5), nil, nil, nil, 0.89891051871245042, 1.9167323977790519e-05, 2.014340637394641e-05),
    ]

    /// Both absent, or equal to a relative 1e-10.
    static func agrees(_ value: Double?, _ reference: Double?) -> Bool {
        guard let value, let reference else { return value == nil && reference == nil }
        return abs(value - reference) <= 1e-10 * abs(reference)
    }

    @Test("The Workbench's combined calculation gives the expected numbers, and its numbers are the tools' numbers")
    func combinedCalculationIsUnchanged() {
        for g in Self.golden {
            let analysis = ThreeOmegaFitUseCase().analyse(signals: g.signals)
            let r = analysis.result
            #expect(Self.agrees(r.rahe1omega, g.rahe1) && r.rahe1omegaWA == g.rahe1WA && r.hc1omega == g.hc1 && r.hc3omega == g.hc3, "\(g.name)")
            #expect(r.v3omegaWindow == g.window && Self.agrees(r.v3omegaFit, g.fit), "\(g.name)")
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
        #expect(X.highField(field: up, loop: up).value == nil)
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

    /// A loop of height ±1 with a linear background and an offset, scanned −1.2 T → +1.2 T → −1.2 T in 0.1 T steps: M = tanh((H ∓ hc) / width).
    static func coarseLoop(hc: Double, width: Double, startPositive: Bool = false) -> (field: [Double], values: [Double]) {
        let up = (-12...12).map { Double($0) / 10 }, scan = up + up.dropLast().reversed()
        let values = scan.enumerated().map { i, h in tanh((i < up.count ? h - hc : h + hc) / width) + 0.7 * h + 0.3 }
        guard startPositive else { return (scan, values) }
        // The same loop seen from the other end: H → −H, M → −M.
        return (scan.map { -$0 }, zip(scan, values).map { h, v in -(v - 0.7 * h - 0.3) - 0.7 * h + 0.3 })
    }

    @Test("HFE reads only the branch that comes back from the largest field, so a loop that switches inside the fit range keeps its height (#804)", arguments: [0.2, 0.5, 0.7, 0.8, 0.9, 1.0])
    func highFieldReadsTheSaturatedBranch(hc: Double) throws {
        for startPositive in [false, true] {
            let l = Self.coarseLoop(hc: hc, width: 0.05, startPositive: startPositive)
            let value = try #require(X.highField(field: l.field, loop: l.values).value)
            #expect(abs(value - 1) < 0.01, "Hc \(hc), startPositive \(startPositive): \(value)")
            let lines = try #require(X.highFieldLines(field: l.field, loop: l.values))
            #expect(0.5 * (lines.positiveIntercept - lines.negativeIntercept) == value)
        }
    }

    @Test("HFE has no value, and says why, when the loop is still open at the largest field or the scan never returns from it (#804)")
    func highFieldNeedsASaturatedLoop() {
        for (hc, width) in [(1.1, 0.05), (1.0, 0.2)] {
            let l = Self.coarseLoop(hc: hc, width: width)
            let open = X.highField(field: l.field, loop: l.values)
            #expect(open.value == nil && open.reason?.contains("still open") == true, "\(hc) \(width): \(open)")
            #expect(X.highFieldLines(field: l.field, loop: l.values) == nil)
            // The window average reads the same loop and keeps its own value; it is not offered as HFE.
            #expect(X.windowAverage(field: l.field, loop: l.values).value != nil)
        }
        // A closed loop without hysteresis is saturated: a small opening at zero field is no reason to refuse it.
        let soft = Self.coarseLoop(hc: 0, width: 0.2)
        #expect(abs((X.highField(field: soft.field, loop: soft.values).value ?? 0) - 1) < 0.01)
        // One direction only: the far side is reached from the other state and never left again.
        let oneWay = Array(Self.coarseLoop(hc: 0.5, width: 0.05).field.prefix(25))
        let half = X.highField(field: oneWay, loop: oneWay)
        #expect(half.value == nil && half.reason?.contains("does not return") == true)
    }

    @Test("Field readings that wobble around the edge of the fit range do not let the switching branch in (#804)")
    func fieldJitterDoesNotAddTheOtherBranch() throws {
        var l = Self.coarseLoop(hc: 0.9, width: 0.02)
        // On the way up, just inside the cut (0.84 T), the reading steps back below it and in again.
        let at = try #require(l.field.firstIndex(of: 0.8))
        l.field.insert(contentsOf: [0.845, 0.835], at: at + 1)
        l.values.insert(contentsOf: [0.845, 0.835].map { tanh(($0 - 0.9) / 0.02) + 0.7 * $0 + 0.3 }, at: at + 1)
        let value = try #require(X.highField(field: l.field, loop: l.values).value)
        #expect(abs(value - 1) < 0.01, "\(value)")
    }
}
