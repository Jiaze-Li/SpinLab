import Foundation

/// Size and direction of the fold orders found, and the axes about which the curve reads the same both ways.
struct SymmetryAxes {
    struct Component: Codable, Equatable, Sendable {
        var fold: Int
        /// Half the distance from peak to valley. Only a lower limit when `peakDeg` is missing.
        var amplitude: Double
        var amplitudeError: Double?
        /// The first peak; the next ones follow every 360°/fold. nil when these angles do not show where it is.
        var peakDeg: Double?
        var peakErrorDeg: Double?
    }

    struct Mirror: Codable, Equatable, Sendable {
        enum State: String, Codable, Sendable {
            /// One fold order alone always has such axes, so they show nothing new.
            case alwaysThere
            /// Several fold orders share an axis, which they need not.
            case shared
            /// Several fold orders without a common axis.
            case none
            case cannotJudge
        }
        var state: State
        var axesDeg: [Double]
    }

    let offset: Double
    let components: [Component]
    let mirror: Mirror

    init(_ evidence: SymmetryEvidence, folds: [Int]) {
        let fit = SymmetryFit(evidence.points, folds: folds)
        let freedom = evidence.points.count - 1 - fit.rank
        let noise = evidence.errorsHold || freedom > 0 ? evidence.noise(of: fit) : nil
        offset = fit.coefficients[0]
        components = folds.enumerated().map { index, fold in
            let (x, y) = (1 + 2 * index, 2 + 2 * index)
            let (a, b) = (fit.coefficients[x], fit.coefficients[y])
            let amplitude = (a * a + b * b).squareRoot()
            let whole = evidence.visible[fold] == 2 && amplitude > 0
            func spread(_ along: (Double, Double)) -> Double? {
                let c = fit.covariance
                let variance = along.0 * along.0 * c[x][x] + 2 * along.0 * along.1 * c[x][y] + along.1 * along.1 * c[y][y]
                return noise.map { (max(variance, 0) * $0).squareRoot() }
            }
            let along = amplitude > 0 ? (a / amplitude, b / amplitude) : (0, 0)
            let period = 360 / Double(fold)
            let peak = (atan2(b, a) * 180 / .pi / Double(fold) + period).truncatingRemainder(dividingBy: period)
            return Component(
                fold: fold, amplitude: amplitude, amplitudeError: spread(along), peakDeg: whole ? peak : nil,
                peakErrorDeg: whole ? spread((-along.1, along.0)).map { $0 / amplitude * 180 / .pi / Double(fold) } : nil
            )
        }
        mirror = Self.mirror(components)
    }

    private static func mirror(_ components: [Component]) -> Mirror {
        let located = components.compactMap { part in part.peakDeg.map { (fold: Double(part.fold), peak: $0, error: part.peakErrorDeg) } }
        guard !located.isEmpty, located.count == components.count else { return .init(state: .cannotJudge, axesDeg: []) }
        if located.count == 1 {
            let step = 180 / located[0].fold
            let first = located[0].peak.truncatingRemainder(dividingBy: step)
            return .init(state: .alwaysThere, axesDeg: (0..<components[0].fold).map { first + Double($0) * step })
        }
        // Peak errors in the phase of each fold order; below a thousandth they are rounding.
        let phases = located.map { ($0.fold, $0.peak, max(($0.error ?? 90) * $0.fold * .pi / 180, 1e-3)) }
        func misfit(_ axis: Double) -> Double {
            phases.reduce(0) { $0 + pow(sin($1.0 * (axis - $1.1) * .pi / 180) / $1.2, 2) }
        }
        let common = SymmetryEvidence.common(components.map(\.fold))
        let step = 180 / Double(common)
        let best = stride(from: 0, to: step, by: 0.05).map { (misfit($0), $0) }.min { $0 < $1 } ?? (0, 0)
        let chance = SymmetryStatistics.chiSquareTail(best.0, freedom: components.count - 1)
        if chance < 0.01 { return .init(state: .none, axesDeg: []) }
        // Loose directions agree with any axis.
        let loose = phases.reduce(0) { $0 + $1.2 * $1.2 }.squareRoot()
        guard chance > 0.05, loose < 0.35 else { return .init(state: .cannotJudge, axesDeg: []) }
        return .init(state: .shared, axesDeg: (0..<common).map { best.1 + Double($0) * step })
    }
}
