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

    /// R_AHE by HFE = (b⁺ − b⁻) / 2, with b± the H = 0 intercepts of the linear fits of the loop for H > highFrac·Hmax and
    /// H < −highFrac·Hmax. The result is in the unit of the loop.
    static func highField(field: [Double], loop: [Double], settings: Settings = Settings()) -> Outcome {
        guard let lines = highFieldLines(field: field, loop: loop, settings: settings) else {
            return .absent("too few high-field points: HFE needs at least \(settings.minHighFieldPoints) points with |H| above \(percent(settings.highFrac)) of the largest field on each side")
        }
        return .value(0.5 * (lines.positiveIntercept - lines.negativeIntercept))
    }

    /// The two lines HFE fits (slope and H = 0 intercept for each side); the fit view draws them. nil when either side has too
    /// few points.
    struct HighFieldLines: Sendable, Equatable {
        var positiveSlope: Double
        var positiveIntercept: Double
        var negativeSlope: Double
        var negativeIntercept: Double
    }

    static func highFieldLines(field H: [Double], loop V: [Double], settings: Settings = Settings()) -> HighFieldLines? {
        guard H.count == V.count, !H.isEmpty, let hMax = H.map({ abs($0) }).max() else { return nil }
        let cut = settings.highFrac * hMax
        var hPos: [Double] = [], vPos: [Double] = [], hNeg: [Double] = [], vNeg: [Double] = []
        for (h, v) in zip(H, V) {
            if h > cut { hPos.append(h); vPos.append(v) }
            if h < -cut { hNeg.append(h); vNeg.append(v) }
        }
        guard hPos.count >= settings.minHighFieldPoints, hNeg.count >= settings.minHighFieldPoints,
              let (kPos, bPos) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: hPos, y: vPos),
              let (kNeg, bNeg) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: hNeg, y: vNeg) else { return nil }
        return HighFieldLines(positiveSlope: kPos, positiveIntercept: bPos, negativeSlope: kNeg, negativeIntercept: bNeg)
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
