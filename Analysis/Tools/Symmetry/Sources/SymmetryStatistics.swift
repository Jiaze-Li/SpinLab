import AnalysisFramework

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

    /// ln of Simpson's integral over the grid of exp(`logs`).
    private static func integral(_ logs: [Double]) -> Double {
        let largest = logs.max() ?? 0
        var sum = 0.0
        for index in 0..<nodes {
            sum += (index == 0 || index == nodes - 1 ? 1 : index % 2 == 1 ? 4 : 2) * exp(logs[index] - largest)
        }
        return largest + log(step / 3 * sum)
    }

    /// The noise is unknown: `freedom` values beyond the constant part, `parameters` beside it, `explained` the share of the scatter they explain.
    static func logEvidence(freedom: Int, parameters: Int, explained: Double) -> Double {
        let rest = 1 - explained, power = Double(freedom) / 2, falloff = Double(parameters + 1) / 2
        var logs = grid
        for index in 0..<nodes { logs[index] = -logs[index] * falloff - power * log(rest + explained * decay[index]) }
        return log(0.5) + integral(logs)
    }

    /// The errors are known: `chiSquare` is what the parameters explain in units of the errors.
    static func logEvidence(parameters: Int, chiSquare: Double) -> Double {
        let falloff = Double(parameters + 1) / 2
        var logs = grid
        for index in 0..<nodes { logs[index] = -logs[index] * falloff + (1 - decay[index]) * chiSquare / 2 }
        return log(0.5) + integral(logs)
    }

    /// How often chance alone gives at least this chi square (Wilson and Hilferty's approximation).
    static func chiSquareTail(_ value: Double, freedom: Int) -> Double {
        let width = 2 / (9 * Double(freedom))
        return 0.5 * erfc((cbrt(max(value, 0) / Double(freedom)) - (1 - width)) / (2 * width).squareRoot())
    }

    /// The multiple of its standard error a value stays below with this probability (Student's t).
    static func quantile(_ probability: Double, freedom: Int) -> Double {
        let freedom = Double(freedom)
        let whole = Double.pi.squareRoot() * exp(logGamma(freedom / 2) - logGamma((freedom + 1) / 2)) / 2
        func below(_ x: Double) -> Double {
            let parts = 200, width = atan(x / freedom.squareRoot()) / Double(parts)
            var sum = 0.0
            for part in 0...parts {
                let weight: Double = part == 0 || part == parts ? 1 : part % 2 == 1 ? 4 : 2
                sum += weight * pow(cos(Double(part) * width), freedom - 1)
            }
            return 0.5 + 0.5 * sum * width / 3 / whole
        }
        var low = 0.0, high = 1000.0
        for _ in 0..<60 {
            let middle = (low + high) / 2
            if below(middle) < probability { low = middle } else { high = middle }
        }
        return high
    }

    /// Five digits: far more than the data carry, and the same on every machine.
    static func rounded(_ value: Double) -> Double { abs(value) > 1e-12 ? AnalysisFramework.rounded(value) : 0 }
}
