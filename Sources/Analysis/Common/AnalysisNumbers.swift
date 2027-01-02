import CryptoKit
import Foundation

/// The little arithmetic that several analyses need. Fixed recipes without state and without random numbers.
package enum AnalysisNumbers {
    /// How often chance alone gives at least this chi square (Wilson and Hilferty's approximation).
    package static func chiSquareTail(_ value: Double, freedom: Int) -> Double {
        let width = 2 / (9 * Double(freedom))
        return 0.5 * erfc((cbrt(max(value, 0) / Double(freedom)) - (1 - width)) / (2 * width).squareRoot())
    }

    /// The multiple of its standard error a value stays below with this probability (Student's t).
    package static func quantile(_ probability: Double, freedom: Int) -> Double {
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

    /// Five digits: far more than the data carry, and the same on every machine.
    package static func rounded(_ value: Double) -> Double {
        guard value.isFinite, abs(value) > 1e-12 else { return 0 }
        return Double(String(format: "%.4e", value)) ?? value
    }

    /// The id of a result, made from everything its answer depends on: who has the same input can calculate the same id.
    package static func identity(_ prefix: String, of data: Data) -> String {
        "\(prefix)-" + SHA256.hash(data: data).prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}
