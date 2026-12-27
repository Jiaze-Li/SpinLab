import Foundation

/// Extracts the coercive field Hc from a hysteresis loop using ascending and descending scan branches.
package enum HysteresisCoerciveField {

    /// A coercive field value in the unit of `field`, or why it cannot be determined.
    package enum Outcome: Sendable, Equatable {
        case value(Double)
        case absent(String)

        package var value: Double? { if case let .value(v) = self { return v } else { return nil } }
        package var reason: String? { if case let .absent(why) = self { return why } else { return nil } }
    }

    /// Hc = |H_asc − H_desc| / 2, with H_asc and H_desc the fields where the loop crosses its midpoint
    /// (max + min) / 2 on an ascending and a descending scan segment in scan order.
    package static func extract(
        field H: [Double],
        loop R: [Double],
        transitionClusterFraction: Double = 0.05
    ) -> Outcome {
        guard H.count == R.count, H.count >= 4 else { return .absent("the loop has fewer than 4 points") }
        let finiteR = R.filter(\.isFinite)
        guard let rMax = finiteR.max(), let rMin = finiteR.min(), rMax.isFinite, rMin.isFinite else {
            return .absent("the loop has no finite extremes")
        }
        let rMid = 0.5 * (rMax + rMin)
        var found: [Double] = []
        for ascending in [true, false] {
            switch crossing(H: H, R: R, target: rMid, ascending: ascending, transitionClusterFraction: transitionClusterFraction) {
            case let .field(h):
                found.append(h)
            case .none:
                return .absent("no midpoint crossing in the \(ascending ? "ascending" : "descending") field direction")
            case .ambiguous:
                return .absent("more than one midpoint crossing in the \(ascending ? "ascending" : "descending") field direction, farther apart than \(percent(transitionClusterFraction)) of the largest field")
            }
        }
        let hc = 0.5 * abs(found[0] - found[1])
        return hc.isFinite ? .value(hc) : .absent("the crossing fields are not finite")
    }

    private static func percent(_ fraction: Double) -> String { String(format: "%g%%", fraction * 100) }

    private enum Crossing { case field(Double), none, ambiguous }

    /// Linear interpolation of the field where R crosses `target`, on adjacent samples whose field step has the requested
    /// direction. Samples with ΔH == 0 or non-finite values are skipped; a plateau keeps the active direction. Crossings within
    /// `transitionClusterFraction × Hmax` of each other are one transition and averaged; farther apart they are ambiguous.
    private static func crossing(
        H: [Double],
        R: [Double],
        target: Double,
        ascending: Bool,
        transitionClusterFraction: Double
    ) -> Crossing {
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
        guard hi - lo <= transitionClusterFraction * hMax else { return .ambiguous }
        return .field(crossings.reduce(0, +) / Double(crossings.count))
    }
}
