import Foundation

/// How far the values of one loop can be trusted: the noise of its points, the error of its HFE and the part of it that does
/// not reverse with the field. Formulas: THREE_OMEGA_PHYSICS.md §3, "Quality of one loop".
extension ThreeOmegaLoopExtraction {
    /// In the unit of the loop. nil where the loop has too few points to tell.
    struct Quality: Codable, Equatable, Sendable {
        /// The HFE value; also of a loop that only its noise keeps from counting as saturated, which has no `highField`.
        var hfe: Double?
        /// The standard error of `hfe` from the scatter of the fitted points.
        var hfeError: Double?
        /// The noise of a single point.
        var noise: Double?
        /// The change from zero to the largest field that has the same sign on both sides.
        var even: Double?
    }

    /// A loop is open only when its two branches are apart by this many times the error of that distance.
    private static let openErrors = 3.0

    static func quality(field: [Double], loop: [Double], settings: Settings = Settings()) -> Quality? {
        guard field.count == loop.count else { return nil }
        let points = zip(field, loop).filter { $0.isFinite && $1.isFinite }
        let H = points.map(\.0), V = points.map(\.1)
        guard let hMax = H.map({ abs($0) }).max(), hMax > 0 else { return nil }
        var quality = Quality(noise: pointNoise(H: H, V: V, cut: settings.highFrac * hMax), even: evenPart(H: H, V: V))
        guard case let .success(branches) = highFieldBranches(field: H, loop: V, settings: settings) else { return quality }

        let lines = branches.lines, sides = branches.fitted
        let residuals = sides.positive.map { V[$0] - lines.positiveSlope * H[$0] - lines.positiveIntercept }
            + sides.negative.map { V[$0] - lines.negativeSlope * H[$0] - lines.negativeIntercept }
        let scatter = (residuals.reduce(0) { $0 + $1 * $1 } / Double(max(1, residuals.count - 4))).squareRoot()
        let point = max(quality.noise ?? 0, scatter)
        quality.hfeError = point * hypot(interceptError(sides.positive.map { H[$0] }), interceptError(sides.negative.map { H[$0] })) / 2

        let gapError = branches.compared.isEmpty ? 0
            : point * branches.compared.reduce(0) { $0 + 1 / Double($1) + 1.0 / 3 }.squareRoot() / Double(branches.compared.count)
        let closed = branches.gap <= settings.maxOpenFraction * 2 * abs(lines.height) || branches.gap < openErrors * gapError
        quality.hfe = closed ? lines.height : nil
        return quality
    }

    /// From the second differences beyond the cut, where the signal is a straight line: their RMS / √6.
    private static func pointNoise(H: [Double], V: [Double], cut: Double) -> Double? {
        guard H.count >= 3 else { return nil }
        let squares = (1..<(H.count - 1)).compactMap { i -> Double? in
            let same = [i - 1, i, i + 1].allSatisfy { abs(H[$0]) > cut && (H[$0] > 0) == (H[i] > 0) }
            guard same else { return nil }
            let second = V[i - 1] - 2 * V[i] + V[i + 1]
            return second * second
        }
        guard squares.count > 3 else { return nil }
        return (squares.reduce(0, +) / Double(squares.count) / 6).squareRoot()
    }

    /// |(V(+H) + V(−H)) / 2 − V(0)| at the largest field that both sides reach.
    private static func evenPart(H: [Double], V: [Double]) -> Double? {
        guard let top = H.max(), let bottom = H.min() else { return nil }
        let reach = min(top, -bottom)
        func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        func end(_ sign: Double) -> Double? {
            mean(H.indices.filter { sign * H[$0] >= 0.9 * reach && sign * H[$0] <= 1.02 * reach }.map { V[$0] })
        }
        let atZero = H.indices.dropLast().filter { H[$0] * H[$0 + 1] <= 0 && H[$0] != H[$0 + 1] }.map {
            V[$0] - H[$0] * (V[$0 + 1] - V[$0]) / (H[$0 + 1] - H[$0])
        }
        guard reach > 0, let plus = end(1), let minus = end(-1), let zero = mean(atZero) else { return nil }
        return abs((plus + minus) / 2 - zero)
    }

    /// The error of a line's value at x = 0 for a point noise of 1.
    private static func interceptError(_ x: [Double]) -> Double {
        let mean = x.reduce(0, +) / Double(x.count)
        let spread = x.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        return (1 / Double(x.count) + mean * mean / spread).squareRoot()
    }
}
