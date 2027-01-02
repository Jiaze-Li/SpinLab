import Foundation

/// The few statistical functions the symmetry tool needs. Every one is a fixed numerical recipe without random numbers.
///
/// Which fold orders are in the data is a comparison of linear regression models. The evidence of a model against "no angle
/// dependence" is its Bayes factor under the hyper-g prior with a = 3 (Liang et al., J. Am. Stat. Assoc. 103, 410 (2008)):
/// it grows with what the model explains, falls with the number of its parameters and stays near 1 for a model that merely
/// uses up all the points, so a perfect fit without spare points proves nothing.
enum SymmetryStatistics {
    private static let nodes = 121
    private static let step = 30.0 / Double(nodes - 1)
    private static let grid = (0..<nodes).map { Double($0) * step }
    private static let decay = grid.map { exp(-$0) }

    /// ln of Simpson's integral over the grid of exp(`log`).
    private static func integral(_ log: (Int) -> Double) -> Double {
        let values = (0..<nodes).map(log)
        let largest = values.max() ?? 0
        var sum = 0.0
        for index in 0..<nodes {
            sum += (index == 0 || index == nodes - 1 ? 1 : index % 2 == 1 ? 4 : 2) * exp(values[index] - largest)
        }
        return largest + Foundation.log(step / 3 * sum)
    }

    /// The noise is unknown: `count` values, `parameters` beside the mean, `explained` the share of the scatter they explain.
    static func logEvidence(count: Int, parameters: Int, explained: Double) -> Double {
        let rest = 1 - explained, power = Double(count - 1) / 2, falloff = Double(parameters + 1) / 2
        return Foundation.log(0.5) + integral { -grid[$0] * falloff - power * Foundation.log(rest + explained * decay[$0]) }
    }

    /// The errors are known: `chiSquare` is what the parameters explain in units of the errors.
    static func logEvidence(parameters: Int, chiSquare: Double) -> Double {
        let falloff = Double(parameters + 1) / 2
        return Foundation.log(0.5) + integral { -grid[$0] * falloff + (1 - decay[$0]) * chiSquare / 2 }
    }

    /// How often chance alone gives at least this chi square (Wilson and Hilferty's approximation).
    static func chiSquareTail(_ value: Double, freedom: Int) -> Double {
        let width = 2 / (9 * Double(freedom))
        return 0.5 * erfc((cbrt(max(value, 0) / Double(freedom)) - (1 - width)) / (2 * width).squareRoot())
    }

    /// The multiple of its standard error a value stays below with this probability (Student's t).
    static func quantile(_ probability: Double, freedom: Int) -> Double {
        let freedom = Double(freedom)
        let whole = Double.pi.squareRoot() * exp(lgamma(freedom / 2) - lgamma((freedom + 1) / 2)) / 2
        func below(_ x: Double) -> Double {
            let parts = 200, width = atan(x / freedom.squareRoot()) / Double(parts)
            let sum = (0...parts).reduce(0.0) { $0 + ($1 == 0 || $1 == parts ? 1 : $1 % 2 == 1 ? 4 : 2) * pow(cos(Double($1) * width), freedom - 1) }
            return 0.5 + 0.5 * sum * width / 3 / whole
        }
        var low = 0.0, high = 1000.0
        for _ in 0..<60 {
            let middle = (low + high) / 2
            if below(middle) < probability { low = middle } else { high = middle }
        }
        return high
    }
}
