import Foundation

/// How well every combination of fold orders explains a set of points, as probabilities that add up to 1.
///
/// "No angle dependence" starts with the same weight as all single fold orders together; combinations start with less the more
/// fold orders they need. So one fold order is preferred over two unless the data ask for two.
struct SymmetryEvidence {
    /// The rotations a crystal can have. Other periods are not looked for.
    static let candidates = [1, 2, 3, 4, 6]
    /// A fold order with at least this share of the angle dependence (amplitude squared) is its main one.
    static let mainShare = 0.75
    private static let startWeight = [1, 1, 0.5, 0.25, 0.125, 0.0625]

    private struct Model {
        var folds: [Int]
        var rank: Int
        var explained: Double
        var basis: [[Double]]
        var probability = 0.0
        /// The fold order with the main share; nil when there is none.
        var main: Int?
    }

    let points: [SymmetryInput.Point]
    /// The measured angles on one turn, each once.
    let angles: [Double]
    /// The part of the turn between the first and the last angle, across the largest gap.
    let arc: Double
    /// Parameters the angles determine for each candidate: 2 all, 1 the amplitude along one direction only, 0 nothing.
    let visible: [Int: Int]
    let mean: Double
    /// Weighted sum of squares around the mean.
    let scatter: Double
    /// The given errors are used as they are; false when none were given or they are smaller than the scatter allows.
    private(set) var errorsHold: Bool
    /// How many times larger the scatter is than the given errors, when they do not hold.
    private(set) var errorsTooSmallBy: Double?
    private var models: [Model] = []

    var seen: [Int] { Self.candidates.filter { visible[$0] != 0 } }

    init(_ points: [SymmetryInput.Point]) {
        self.points = points
        let weights = points.map { 1 / ($0.error ?? 1) }
        let values = zip(points, weights).map { $0.value * $1 }
        let keys = Set(points.map(\.key)).sorted()
        angles = keys.map { Double($0) / 1000 }
        let gaps = zip(angles, angles.dropFirst()).map { $1 - $0 } + [(angles.first ?? 0) + 360 - (angles.last ?? 0)]
        arc = 360 - (gaps.max() ?? 360)
        mean = SymmetryFit.dot(values, weights) / SymmetryFit.dot(weights, weights)
        let centred = zip(values, weights).map { [mean] in $0 - mean * $1 }
        scatter = SymmetryFit.dot(centred, centred)
        errorsHold = points.allSatisfy { $0.error != nil }

        // Every column without its constant part; a model adds its columns to those of the model without its last fold order.
        let size = SymmetryFit.dot(weights, weights).squareRoot()
        let constant = weights.map { $0 / size }
        func grown(_ basis: [[Double]], by fold: Int) -> [[Double]] {
            var basis = basis
            for wave in [cos, sin] as [(Double) -> Double] {
                let column = zip(points, weights).map { wave(Double(fold) * $0.angleDeg * .pi / 180) * $1 }
                let rest = SymmetryFit.orthogonal(column, to: [constant] + basis).rest
                let length = SymmetryFit.dot(rest, rest).squareRoot()
                if length > 1e-6 * size { basis.append(rest.map { $0 / length }) }
            }
            return basis
        }
        visible = Dictionary(uniqueKeysWithValues: Self.candidates.map { ($0, grown([], by: $0).count) })
        var built: [Model] = [Model(folds: [], rank: 0, explained: 0, basis: [])]
        var layer = built
        for _ in Self.candidates {
            layer = layer.flatMap { smaller in
                seen.filter { $0 > smaller.folds.last ?? 0 }.map { fold in
                    let basis = grown(smaller.basis, by: fold)
                    let explained = basis.reduce(0) { sum, vector in let share = SymmetryFit.dot(vector, centred); return sum + share * share }
                    return Model(folds: smaller.folds + [fold], rank: basis.count, explained: explained, basis: basis)
                }
            }
            built += layer
        }
        // A combination that these angles cannot tell from a part of itself says nothing of its own.
        models = built.filter { model in
            !built.contains { $0.rank == model.rank && $0.folds.count < model.folds.count && Set($0.folds).isSubset(of: model.folds) }
        }
        weigh()
        if errorsHold, let best = models.max(by: { $0.probability < $1.probability }) {
            let freedom = points.count - 1 - best.rank, left = max(scatter - best.explained, 0)
            if freedom > 0, SymmetryStatistics.chiSquareTail(left, freedom: freedom) < 0.01 {
                errorsTooSmallBy = (left / Double(freedom)).squareRoot()
                errorsHold = false
                weigh()
            }
        }
        for index in models.indices where models[index].probability > 1e-9 {
            let powers = SymmetryFit(points, folds: models[index].folds).powers
            models[index].main = zip(models[index].folds, powers).first { $0.1 >= Self.mainShare * powers.reduce(0, +) }?.0
        }
    }

    private mutating func weigh() {
        let sameSize = Dictionary(grouping: models, by: \.folds.count).mapValues { Double($0.count) }
        let flat = scatter <= 1e-20 * points.reduce(0) { $0 + pow($1.value / ($1.error ?? 1), 2) }
        let logs = models.map { model -> Double in
            let start = log(Self.startWeight[model.folds.count] / (sameSize[model.folds.count] ?? 1))
            if model.rank == 0 { return start }
            if errorsHold { return start + SymmetryStatistics.logEvidence(parameters: model.rank, chiSquare: model.explained) }
            guard model.rank <= points.count - 2, !flat else { return start }
            return start + SymmetryStatistics.logEvidence(count: points.count, parameters: model.rank, explained: min(model.explained / scatter, 1 - 1e-9))
        }
        let largest = logs.max() ?? 0
        let total = logs.reduce(0) { $0 + exp($1 - largest) }
        for index in models.indices { models[index].probability = exp(logs[index] - largest) / total }
    }

    /// Probability that the values do not depend on the angle.
    var flat: Double { models.first { $0.folds.isEmpty }?.probability ?? 0 }

    /// Probability that a fold order is among those in the data.
    func present(_ fold: Int) -> Double { models.reduce(0) { $0 + ($1.folds.contains(fold) ? $1.probability : 0) } }

    /// Probability that a fold order describes the data as a whole: every part repeats with it, or it is the main one.
    func support(_ fold: Int) -> Double {
        models.reduce(0) { sum, model in
            let whole = fold > 1 && !model.folds.isEmpty && Self.common(model.folds) == fold
            return sum + (whole || model.main == fold ? model.probability : 0)
        }
    }

    /// The rotation that every one of these fold orders repeats with.
    static func common(_ folds: [Int]) -> Int {
        folds.reduce(0) { a, b in
            var (a, b) = (a, b)
            while b != 0 { (a, b) = (b, a % b) }
            return a
        }
    }

    /// The likeliest combinations with their probability.
    func likeliest(_ count: Int) -> [(folds: [Int], probability: Double)] {
        models.enumerated().sorted { ($1.element.probability, $0.offset) < ($0.element.probability, $1.offset) }.prefix(count)
            .map { ($0.element.folds, $0.element.probability) }
    }

    /// Variance of a value of weight 1 beside a fit.
    func noise(of fit: SymmetryFit) -> Double {
        errorsHold ? 1 : fit.remaining / Double(max(points.count - 1 - fit.rank, 1))
    }
}
