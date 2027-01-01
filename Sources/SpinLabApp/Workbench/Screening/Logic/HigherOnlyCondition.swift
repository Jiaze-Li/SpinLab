import Foundation
import SpinLabCore

/// `higheronly(2w, 3w)`: whether R_AHE of 2ω or 3ω depends on the angle while that of 1ω does not, judged on usable loops only.
///
/// The rule, for one harmonic at one temperature, current and frequency:
/// 1. **Scale.** Where the 1ω values of a group fall into two sets about three times apart, the angles of the smaller set (of the
///    larger values when both have as many angles) are left out at every temperature of the Sample.
/// 2. **Sign.** The angles whose 1ω has the opposite sign of most angles in the group are left out of that group.
/// 3. **Usable.** The strongest loop (largest |WA|) has to reach the signal-to-noise ratio, |WA| over the noise of a point. A loop
///    that is open, or whose even part is larger than the strongest loop, is left out. The angle with the largest HFE has to reach
///    the ratio itself, or it is left out; a weak angle can be the small one.
/// 4. **Difference.** As in `AngleDependenceCondition`, by HFE and by WA: both have to differ by at least the first limit in the
///    higher harmonic and by at most the second in 1ω, at the same angles. The HFE difference has to exceed its error.
///
/// Only what was not measured (a second angle of a Sample with usable loops, or the 1ω of a difference that is there) cannot be judged. Everything else that is
/// not a yes is a no, also loops that are too poor to show a dependence.
struct HigherOnlyCondition: ScreeningCondition {
    static let forms = [(
        name: "higheronly",
        usage: "higheronly(2w, 3w, 30%, 10%, 8) = R_AHE of 2ω or 3ω differs by at least 30% between the angles and that of 1ω by at most 10%, both by HFE and WA, on loops with a signal-to-noise ratio of at least 8"
    )]
    /// The gains between which two sets of 1ω values count as measured on two scales.
    private static let scaleStep = 2.8...3.4
    /// Reported in place of a difference without any error.
    private static let largestReportedErrors = 99.0

    private let harmonics: [Int]
    private var variesPercent = 30.0
    private var flatPercent = 10.0
    private var signalToNoise = 8.0

    init(name: String, arguments: [String]) throws {
        let split = arguments.firstIndex { !"wω".contains($0.last ?? " ") } ?? arguments.count
        harmonics = try arguments[..<split].map { try ScreeningConditions.harmonic($0, in: name) }
        let limits = arguments[split...].map { $0.hasSuffix("%") ? Double($0.dropLast()) : nil }
        let usage = AppError.validation("\(name) takes 2w, 3w or both, then no limit or all three, for example \(name)(2w, 3w, 30%, 10%, 8)")
        guard !harmonics.isEmpty, !harmonics.contains(1), Set(harmonics).count == harmonics.count else { throw usage }
        guard !limits.isEmpty else { return }
        guard limits.count == 3, let varies = limits[0], let flat = limits[1], let ratio = Double(arguments[split + 2]),
              varies > 0, flat > 0, ratio > 0, varies <= 200, flat < varies, ratio.isFinite else { throw usage }
        (variesPercent, flatPercent, signalToNoise) = (varies, flat, ratio)
    }

    var text: String {
        "higheronly(\(harmonics.map { "\($0)w" }.joined(separator: ", ")), \(String(format: "%g%%, %g%%, %g", variesPercent, flatPercent, signalToNoise)))"
    }

    func judge(_ group: ScreeningGroup, of sample: [ScreeningGroup]) -> ScreeningFinding {
        var finding = ScreeningFinding(condition: text, verdict: .cannotJudge, because: "")
        let measured = Set(group.values.compactMap(\.angleDeg))
        guard measured.count >= 2 else {
            finding.because = measured.isEmpty ? "no angle can be read from the device names" : "only one angle was measured under one condition"
            finding.nothingToCompare = true
            // A second angle would not help a Sample without one usable loop.
            let recorded = sample.contains { group in group.loops.contains { harmonics.contains($0.harmonic) } }
            if recorded, sample.allSatisfy({ group in harmonics.allSatisfy { usable($0, group.loops).isEmpty } }) {
                finding.verdict = .no
                finding.nothingToCompare = false
                finding.because += ", and no loop of the Sample is closed and clear of noise"
            }
            return finding
        }
        let asked = harmonics.filter { n in group.values.contains { $0.harmonic == n } }
        guard !asked.isEmpty else {
            finding.because = "\(harmonics.map { "\($0)ω" }.joined(separator: " and ")) not recorded"
            return finding
        }
        let leftOut = sample.reduce(into: Set<Double>()) { $0.formUnion(otherScale($1)) }
        let onScale = group.loops.filter { loop in loop.angleDeg.map { !leftOut.contains($0) } ?? false }
        let reversed = oppositeSign(onScale)
        let loops = onScale.filter { loop in loop.angleDeg.map { !reversed.contains($0) } ?? false }
        finding.loops = loops
        let recorded = Set(group.values.filter { $0.harmonic == 1 }.compactMap(\.angleDeg))
        let answers = asked.map { judge($0, loops: loops, controlRecorded: recorded) }
        finding.verdict = answers.contains { $0.verdict == .yes } ? .yes : answers.contains { $0.verdict == .cannotJudge } ? .cannotJudge : .no
        finding.differenceInErrors = answers.filter { $0.verdict == .yes }.compactMap(\.errors).max()
        finding.because = answers.filter { finding.verdict != .yes || $0.verdict == .yes }.map(\.because).joined(separator: ", ")
        for (angles, why) in [(leftOut, "about three times apart"), (reversed, "of opposite sign")] where !angles.isEmpty {
            finding.because += " (left out, 1ω \(why): \(angles.sorted().map { String(format: "%g°", $0) }.joined(separator: ", ")))"
        }
        return finding
    }

    private typealias Angles = [Double: [ScreeningLoop]]

    private func judge(_ n: Int, loops: [ScreeningLoop], controlRecorded: Set<Double>) -> (verdict: ScreeningVerdict, because: String, errors: Double?) {
        var higher = usable(n, loops)
        guard !higher.isEmpty else { return (.no, "\(n)ω has no loop that is closed and clear of noise", nil) }
        if higher.count > 1, let top = higher.max(by: { Self.height($0.value) < Self.height($1.value) }), ratio(top.value) < signalToNoise {
            higher[top.key] = nil
        }
        let control = usable(1, loops)
        let both = higher.filter { control[$0.key] != nil }
        guard both.count >= 2 else {
            if let all = difference(higher), depends(all), higher.keys.contains(where: { !controlRecorded.contains($0) }) {
                return (.cannotJudge, "\(n)ω differs by \(Self.percent(all)) between the angles, but 1ω was not recorded at all of them", nil)
            }
            return (.no, "\(n)ω and 1ω have usable loops together at fewer than two angles", nil)
        }
        guard let found = difference(both), let one = difference(control.filter { both[$0.key] != nil }) else {
            return (.no, "\(n)ω or 1ω is zero at every angle", nil)
        }
        let yes = depends(found) && one.hfe.atMost <= flatPercent && one.wa.atMost <= flatPercent
        let because = "\(n)ω differs by \(Self.percent(found)), \(String(format: "%.1f", found.errors)) times its error, and 1ω by \(Self.percent(one))"
        return (yes ? .yes : .no, because, found.errors)
    }

    // MARK: Usable loops

    private func usable(_ n: Int, _ loops: [ScreeningLoop]) -> Angles {
        let here = loops.filter { $0.harmonic == n && $0.angleDeg != nil }
        let strongest = here.map { abs($0.waOhm) }.max() ?? 0
        guard ratio(here) >= signalToNoise else { return [:] }
        return Dictionary(grouping: here.filter { $0.quality.hfe != nil && ($0.quality.even ?? 0) <= strongest }, by: { $0.angleDeg ?? 0 })
    }

    /// The largest signal-to-noise ratio among the loops. Without a known noise there is no ratio.
    private func ratio(_ loops: [ScreeningLoop]) -> Double {
        loops.map { loop in
            guard let noise = loop.quality.noise else { return 0 }
            return noise > 0 ? abs(loop.waOhm) / noise : loop.waOhm == 0 ? 0 : .infinity
        }.max() ?? 0
    }

    private static func height(_ loops: [ScreeningLoop]) -> Double { loops.compactMap(\.quality.hfe).map { abs($0) }.max() ?? 0 }

    /// The angles of one group whose 1ω is on another scale than that of the others.
    private func otherScale(_ group: ScreeningGroup) -> [Double] {
        let means = usable(1, group.loops).mapValues { loops in
            loops.compactMap(\.quality.hfe).reduce(0) { $0 + abs($1) } / Double(loops.count)
        }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        for at in means.indices.dropFirst() where means[at - 1].value > 0 && Self.scaleStep.contains(means[at].value / means[at - 1].value) {
            let small = means[..<at], large = means[at...]
            return (small.count < large.count ? small : large).map(\.key)
        }
        return []
    }

    /// The angles whose 1ω has the opposite sign of most angles; none without a majority.
    private func oppositeSign(_ loops: [ScreeningLoop]) -> Set<Double> {
        let sums = usable(1, loops).mapValues { $0.compactMap(\.quality.hfe).reduce(0, +) }
        let positive = Set(sums.filter { $0.value > 0 }.keys), negative = Set(sums.filter { $0.value < 0 }.keys)
        return positive.count == negative.count ? [] : positive.count < negative.count ? positive : negative
    }

    // MARK: Difference between the angles

    private struct Difference {
        /// In percent of the largest magnitude.
        var hfe: (atLeast: Double, atMost: Double)
        var wa: (atLeast: Double, atMost: Double)
        /// The HFE difference in units of its error.
        var errors: Double
    }

    private func depends(_ d: Difference) -> Bool {
        d.hfe.atLeast >= variesPercent && d.wa.atLeast >= variesPercent && d.errors > 1
    }

    private static func percent(_ d: Difference) -> String {
        func range(_ r: (atLeast: Double, atMost: Double)) -> String {
            r.atMost - r.atLeast < 0.5 ? String(format: "%.0f%%", r.atMost) : String(format: "%.0f%% to %.0f%%", r.atLeast, r.atMost)
        }
        return "\(range(d.hfe)) (WA \(range(d.wa)))"
    }

    private func difference(_ angles: Angles) -> Difference? {
        func extremes(_ value: (ScreeningLoop) -> Double) -> (range: (atLeast: Double, atMost: Double), high: ScreeningLoop, low: ScreeningLoop)? {
            let spans = angles.sorted { $0.key < $1.key }.compactMap { _, loops -> (low: ScreeningLoop, high: ScreeningLoop)? in
                guard let low = loops.min(by: { value($0) < value($1) }), let high = loops.max(by: { value($0) < value($1) }) else { return nil }
                return (low, high)
            }
            guard spans.count >= 2, let upper = spans.map(\.low).max(by: { value($0) < value($1) }), let lower = spans.map(\.high).min(by: { value($0) < value($1) }),
                  let top = spans.map({ value($0.high) }).max(), let bottom = spans.map({ value($0.low) }).min(), max(abs(top), abs(bottom)) > 0 else { return nil }
            let largest = max(abs(top), abs(bottom))
            return ((max(0, value(upper) - value(lower)) / largest * 100, (top - bottom) / largest * 100), upper, lower)
        }
        func hfe(_ loop: ScreeningLoop) -> Double { loop.quality.hfe ?? 0 }
        guard let byHFE = extremes(hfe), let byWA = extremes(\.waOhm) else { return nil }
        let error = hypot(byHFE.high.quality.hfeError ?? 0, byHFE.low.quality.hfeError ?? 0)
        let gap = max(0, hfe(byHFE.high) - hfe(byHFE.low))
        return Difference(hfe: byHFE.range, wa: byWA.range, errors: error > 0 ? min(gap / error, Self.largestReportedErrors) : gap > 0 ? Self.largestReportedErrors : 0)
    }
}
