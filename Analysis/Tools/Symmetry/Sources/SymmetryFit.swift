import AnalysisFramework

/// Weighted linear least squares of y(θ) = c + Σ aₙ·cos nθ + bₙ·sin nθ over a set of fold orders n. It works on the measured
/// angles as they are, without interpolation. A column the angles cannot tell from the earlier ones is left out, and `rank`
/// says how many parameters beside c the angles really determine.
struct SymmetryFit {
    let folds: [Int]
    let rank: Int
    /// Values left to check the fit with.
    let freedom: Int
    /// false for a quantity that changes its sign with half a turn: it has no constant part, and c stays 0.
    let constant: Bool
    /// c, then a and b of each fold order; 0 for a column that was left out.
    let coefficients: [Double]
    /// Inverse of the normal matrix, in the order of `coefficients`.
    let covariance: [[Double]]
    /// Weighted sum of squares the model leaves.
    let remaining: Double

    private static let tolerance = 1e-6

    static func row(_ angleDeg: Double, folds: [Int], constant: Bool = true) -> [Double] {
        let theta = angleDeg * .pi / 180
        return [constant ? 1 : 0] + folds.flatMap { [cos(Double($0) * theta), sin(Double($0) * theta)] }
    }

    init(_ points: [SymmetryInput.Point], folds: [Int], constant: Bool = true) {
        let weights = points.map { 1 / ($0.error ?? 1) }
        let rows = points.map { Self.row($0.angleDeg, folds: folds, constant: constant) }
        let width = 1 + 2 * folds.count
        var basis: [[Double]] = [], upper: [[Double]] = [], used: [Int] = []
        let columns = (0..<width).map { column in zip(rows, weights).map { $0[column] * $1 } }
        let largest = columns.map { Self.dot($0, $0).squareRoot() }.max() ?? 0
        for (index, column) in columns.enumerated() {
            let (rest, shares) = Self.orthogonal(column, to: basis)
            let size = Self.dot(rest, rest).squareRoot()
            guard size > Self.tolerance * largest else { continue }
            basis.append(rest.map { $0 / size })
            upper.append(shares + [size])
            used.append(index)
        }
        let values = zip(points, weights).map { $0.value * $1 }
        let projected = basis.map { Self.dot($0, values) }
        func back(_ right: [Double]) -> [Double] {
            var x = [Double](repeating: 0, count: used.count)
            for i in used.indices.reversed() {
                var sum = right[i]
                for k in (i + 1)..<max(used.count, i + 1) { sum -= upper[k][i] * x[k] }
                x[i] = sum / upper[i][i]
            }
            return x
        }
        let inverse = used.indices.map { k in back(used.indices.map { $0 == k ? 1 : 0 }) }
        var coefficients = [Double](repeating: 0, count: width)
        var covariance = [[Double]](repeating: coefficients, count: width)
        for (i, value) in back(projected).enumerated() {
            coefficients[used[i]] = value
            for j in used.indices { covariance[used[i]][used[j]] = inverse.reduce(0) { $0 + $1[i] * $1[j] } }
        }
        self.folds = folds
        self.coefficients = coefficients
        self.covariance = covariance
        self.constant = constant
        rank = used.filter { $0 > 0 }.count
        freedom = points.count - used.count
        remaining = zip(rows, zip(values, weights)).reduce(0) { sum, item in
            let miss = item.1.0 - item.1.1 * Self.dot(item.0, coefficients)
            return sum + miss * miss
        }
    }

    /// How many parameters beside the mean these angles determine for these fold orders.
    static func rank(_ folds: [Int], angles: [Double], constant: Bool) -> Int {
        SymmetryFit(angles.map { .init(angleDeg: $0, value: 0) }, folds: folds, constant: constant).rank
    }

    /// Amplitude squared of each fold order.
    var powers: [Double] {
        folds.indices.map { coefficients[1 + 2 * $0] * coefficients[1 + 2 * $0] + coefficients[2 + 2 * $0] * coefficients[2 + 2 * $0] }
    }

    /// The value the model expects at an angle, and the variance of that expectation in units of the noise variance.
    func expected(at angleDeg: Double) -> (value: Double, variance: Double) {
        let row = Self.row(angleDeg, folds: folds, constant: constant)
        return (Self.dot(row, coefficients), zip(row, covariance).reduce(0) { $0 + $1.0 * Self.dot($1.1, row) })
    }

    static func dot(_ a: [Double], _ b: [Double]) -> Double {
        var sum = 0.0
        for index in a.indices { sum += a[index] * b[index] }
        return sum
    }

    /// What is left of a column beside an orthonormal basis, and its share of each basis vector. Done twice against rounding.
    static func orthogonal(_ column: [Double], to basis: [[Double]]) -> (rest: [Double], shares: [Double]) {
        var rest = column
        var shares = [Double](repeating: 0, count: basis.count)
        for _ in 0..<2 {
            for (k, vector) in basis.enumerated() {
                let share = dot(vector, rest)
                shares[k] += share
                for index in rest.indices { rest[index] -= share * vector[index] }
            }
        }
        return (rest, shares)
    }
}
