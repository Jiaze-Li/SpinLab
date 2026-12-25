import Foundation

/// The three numerical extractions of a processed 3ω loop, each on its own: R_AHE by high-field extrapolation (HFE), R_AHE by
/// window average (WA) and the coercive field Hc. Plain values in (the field and the loop, both in scan order, the loop already
/// centred and with its linear background removed), a value or a plain reason out. They know no Sample, Dataset, page, figure
/// or each other: HFE never stands in for WA or the reverse, and a loop with no value for one says why instead of borrowing
/// another. `ThreeOmegaFitUseCase` (the Workbench's combined calculation) and the batch figures and tables call these; nothing
/// else computes them. Formulas: docs/architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md.
enum ThreeOmegaLoopExtraction {

    /// The choices the extractions share; the defaults are the Workbench's.
    struct Settings: Sendable, Equatable {
        /// HFE: points with |H| > highFrac × Hmax on each side are fitted.
        var highFrac = 0.70
        /// HFE: points required on each side.
        var minHighFieldPoints = 3
        /// HFE: the loop counts as saturated when, at this fraction of Hmax (averaged over ± the window), the branch on its way
        /// out differs from the fitted line by no more than `maxOpenFraction` of the distance between the two lines.
        var closureFieldFraction = 0.90
        var closureFieldWindow = 0.05
        var maxOpenFraction = 0.10
        /// Hc: midpoint crossings in one scan direction closer than this fraction of Hmax are one transition (averaged); farther
        /// apart they are ambiguous.
        var transitionClusterFraction = 0.05
        /// WA: closest-to-zero points averaged on each branch.
        var zeroBranchAveragePoints = 3
    }

    /// A value, or why there is none. Never zero, never another method's number.
    enum Outcome: Sendable, Equatable {
        case value(Double)
        case absent(String)

        var value: Double? { if case let .value(v) = self { return v } else { return nil } }
        var reason: String? { if case let .absent(why) = self { return why } else { return nil } }
    }

    /// The three extractions of one loop, each from its own tool.
    struct Extracted: Sendable, Equatable {
        var hfe: Outcome
        var wa: Outcome
        var hc: Outcome
    }

    // MARK: HFE

    /// R_AHE by HFE = (b⁺ − b⁻) / 2, with b± the H = 0 intercepts of the linear fits of the saturated branch on each side:
    /// the points with |H| > highFrac·Hmax that the scan visits on its way back from the largest field. The way out is not
    /// fitted, because a loop that has not switched yet is still in the opposite state there. A loop whose two branches are
    /// still apart near the largest field is not saturated and has no HFE. The result is in the unit of the loop.
    static func highField(field: [Double], loop: [Double], settings: Settings = Settings()) -> Outcome {
        switch highFieldFit(field: field, loop: loop, settings: settings) {
        case let .success(lines): return .value(lines.height)
        case let .failure(absence): return .absent(absence.reason)
        }
    }

    /// The two lines HFE fits (slope and H = 0 intercept for each side); the fit view draws them.
    struct HighFieldLines: Sendable, Equatable {
        var positiveSlope: Double
        var positiveIntercept: Double
        var negativeSlope: Double
        var negativeIntercept: Double

        /// Half the distance between the lines at H = 0.
        var height: Double { 0.5 * (positiveIntercept - negativeIntercept) }
    }

    /// nil exactly when `highField` has no value.
    static func highFieldLines(field: [Double], loop: [Double], settings: Settings = Settings()) -> HighFieldLines? {
        try? highFieldFit(field: field, loop: loop, settings: settings).get()
    }

    private struct Absence: Error { let reason: String }

    private static func highFieldFit(field H: [Double], loop V: [Double], settings: Settings) -> Result<HighFieldLines, Absence> {
        let tooFew = Absence(reason: "too few high-field points: HFE needs at least \(settings.minHighFieldPoints) points with |H| above \(percent(settings.highFrac)) of the largest field on each side, on the way back from it")
        guard H.count == V.count, let hMax = H.map({ abs($0) }).max() else { return .failure(tooFew) }
        let cut = settings.highFrac * hMax
        let positive = highFieldPoints(H: H, cut: cut, side: 1), negative = highFieldPoints(H: H, cut: cut, side: -1)
        for (name, side) in [("positive", positive), ("negative", negative)] where side.back.isEmpty && !side.out.isEmpty {
            return .failure(Absence(reason: "the scan does not return from its largest \(name) field, so no branch there is known to be saturated"))
        }
        func line(_ indices: [Int]) -> (slope: Double, intercept: Double)? {
            guard indices.count >= settings.minHighFieldPoints,
                  let (k, b) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: indices.map { H[$0] }, y: indices.map { V[$0] }) else { return nil }
            return (k, b)
        }
        guard let plus = line(positive.back), let minus = line(negative.back) else { return .failure(tooFew) }
        let lines = HighFieldLines(positiveSlope: plus.slope, positiveIntercept: plus.intercept, negativeSlope: minus.slope, negativeIntercept: minus.intercept)

        // Saturated? The way out must have met the fitted line by `closureFieldFraction` of the largest field.
        let gaps = [(positive.out, plus, 1.0), (negative.out, minus, -1.0)].compactMap { out, fit, sign -> Double? in
            let distance = { (i: Int) in abs(abs(H[i]) / hMax - settings.closureFieldFraction) }
            guard let nearest = out.map(distance).min() else { return nil }
            let near = out.filter { distance($0) <= max(nearest, settings.closureFieldWindow) }
            return sign * near.reduce(0) { $0 + fit.slope * H[$1] + fit.intercept - V[$1] } / Double(near.count)
        }
        let gap = gaps.isEmpty ? 0 : abs(gaps.reduce(0, +) / Double(gaps.count)), full = 2 * abs(lines.height)
        guard gap <= settings.maxOpenFraction * full else {
            return .failure(Absence(reason: "the loop is still open near the largest field, or lost in noise: at \(percent(settings.closureFieldFraction)) of it the two branches differ by more than \(percent(settings.maxOpenFraction)) of the loop height"))
        }
        return .success(lines)
    }

    /// The points beyond the cut on one side: `back` from the largest field inwards (the saturated branch), `out` on the way to
    /// it. Only a stay beyond the cut that reaches the largest field of that side counts as coming back from it, so a field
    /// reading that wobbles around the cut is not a branch.
    private static func highFieldPoints(H: [Double], cut: Double, side: Double) -> (back: [Int], out: [Int]) {
        let largest = (H.map { side * $0 }.max() ?? 0)
        var back: [Int] = [], out: [Int] = []
        for stay in H.indices.split(whereSeparator: { side * H[$0] <= cut }) {
            guard let peak = stay.max(by: { side * H[$0] < side * H[$1] }) else { continue }
            guard side * H[peak] >= 0.95 * largest, stay.upperBound < H.endIndex else { out += stay; continue }
            out += stay.prefix(upTo: peak)
            back += stay.suffix(from: peak)
        }
        return (back, out)
    }

    // MARK: WA

    /// R_AHE by window average: the loop is split at its two zero crossings, each near-zero branch is averaged over the
    /// `zeroBranchAveragePoints` points closest to H = 0, and the result is (positive-state branch − negative-state branch) / 2,
    /// the state being set by the sign of the first field of the scan (+H first: the first branch is the positive state).
    static func windowAverage(field H: [Double], loop V: [Double], settings: Settings = Settings()) -> Outcome {
        guard H.count == V.count, H.count >= 4 else { return .absent("the loop has fewer than 4 points") }
        let N = H.count
        var crossings: [Int] = []
        for i in 0..<(N - 1) where (H[i] >= 0) != (H[i + 1] >= 0) { crossings.append(i) }
        guard crossings.count >= 2 else { return .absent("the field crosses zero fewer than twice, so there are not two near-zero branches") }
        let iFirst = crossings[0], iSecond = crossings[1]
        guard let first = meanClosestToZero(H: H, V: V, range: 0...(iFirst + 1), count: settings.zeroBranchAveragePoints),
              let second = meanClosestToZero(H: H, V: V, range: iSecond...(N - 1), count: settings.zeroBranchAveragePoints),
              let sign = firstNonZeroSign(H) else {
            return .absent("a near-zero branch has no finite point")
        }
        return .value(sign > 0 ? 0.5 * (first - second) : 0.5 * (second - first))
    }

    // MARK: Hc

    /// Hc = |H_asc − H_desc| / 2, with H_asc and H_desc the fields where the loop crosses its midpoint (max + min) / 2 on an
    /// ascending and a descending scan segment. The crossings are found on adjacent samples in scan order. In tesla when the
    /// field is.
    static func coerciveField(field H: [Double], loop R: [Double], settings: Settings = Settings()) -> Outcome {
        guard H.count == R.count, H.count >= 4 else { return .absent("the loop has fewer than 4 points") }
        guard let rMax = R.max(), let rMin = R.min(), rMax.isFinite, rMin.isFinite else { return .absent("the loop has no finite extremes") }
        let rMid = 0.5 * (rMax + rMin)
        var found: [Double] = []
        for ascending in [true, false] {
            switch crossing(H: H, R: R, target: rMid, ascending: ascending, settings: settings) {
            case let .field(h): found.append(h)
            case .none: return .absent("no midpoint crossing in the \(ascending ? "ascending" : "descending") field direction")
            case .ambiguous:
                return .absent("more than one midpoint crossing in the \(ascending ? "ascending" : "descending") field direction, farther apart than \(percent(settings.transitionClusterFraction)) of the largest field")
            }
        }
        let hc = 0.5 * abs(found[0] - found[1])
        return hc.isFinite ? .value(hc) : .absent("the crossing fields are not finite")
    }

    // MARK: Private helpers

    private static func percent(_ fraction: Double) -> String { String(format: "%g%%", fraction * 100) }

    private static func meanClosestToZero(H: [Double], V: [Double], range: ClosedRange<Int>, count: Int) -> Double? {
        let candidates: [(absH: Double, value: Double)] = range.compactMap { i in
            guard H.indices.contains(i), V.indices.contains(i), H[i].isFinite, V[i].isFinite else { return nil }
            return (abs(H[i]), V[i])
        }
        let selected = candidates.sorted { $0.absH < $1.absH }.prefix(max(1, count))
        guard !selected.isEmpty else { return nil }
        return selected.reduce(0.0) { $0 + $1.value } / Double(selected.count)
    }

    private static func firstNonZeroSign(_ H: [Double]) -> Int? {
        for h in H where h.isFinite && abs(h) > 1e-12 { return h > 0 ? 1 : -1 }
        return nil
    }

    private enum Crossing { case field(Double), none, ambiguous }

    // Linear interpolation of the field where R crosses `target`, on adjacent samples whose field step has the requested
    // direction. Samples with ΔH == 0 or non-finite values are skipped; a plateau keeps the active direction. Crossings within
    // `transitionClusterFraction × Hmax` of each other are one transition and averaged; farther apart they are ambiguous.
    private static func crossing(H: [Double], R: [Double], target: Double, ascending: Bool, settings: Settings) -> Crossing {
        guard H.count == R.count, H.count >= 2 else { return .none }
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
            if dH != 0 { currentAscending = (dH > 0) }
            guard currentAscending == ascending else { continue }
            let s1 = R[i] - target, s2 = R[i + 1] - target
            guard (s1 < 0 && s2 >= 0) || (s1 > 0 && s2 <= 0) else { continue }
            crossings.append(dH == 0 ? x1 : x1 + (-s1) * dH / (s2 - s1))
        }
        guard let lo = crossings.min(), let hi = crossings.max() else { return .none }
        let hMax = H.filter(\.isFinite).map { abs($0) }.max() ?? 0
        guard hi - lo <= settings.transitionClusterFraction * hMax else { return .ambiguous }
        return .field(crossings.reduce(0, +) / Double(crossings.count))
    }
}
