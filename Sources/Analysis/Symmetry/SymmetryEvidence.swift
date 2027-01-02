import AnalysisCommon
import Foundation

/// How well every combination of fold orders explains a set of points, as probabilities that add up to 1.
///
/// "No angle dependence" starts with the same weight as all single fold orders together; combinations start with less the more
/// fold orders they need. So one fold order is preferred over two unless the data ask for two.
struct SymmetryEvidence {
    /// The rotations a crystal can have. Other periods are not looked for.
    static let rotations = [1, 2, 3, 4, 6]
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

    /// What half a turn does; the points then lie on half a turn (`SymmetryHalfTurn`).
    let halfTurn: SymmetryInput.HalfTurn?
    /// The fold orders that are looked for: those the rule for half a turn allows.
    let candidates: [Int]
    /// The part of the turn on which every direction lies once.
    let turn: Double
    /// As they were given.
    let points: [SymmetryInput.Point]
    /// One value for each angle, the mean of its repeats. Everything is calculated with these: repeats tell how well the value of an
    /// angle is known, but a device measured three times is not three devices, so they never count as further angles.
    let used: [SymmetryInput.Point]
    /// The measured angles on one turn, each once.
    let angles: [Double]
    /// The part of the turn between the first and the last angle, across the largest gap.
    let arc: Double
    /// Parameters the angles determine for each candidate: 2 all, 1 the amplitude along one direction only, 0 nothing.
    let visible: [Int: Int]
    let mean: Double
    /// Weighted sum of squares around the mean (around 0 without a constant part).
    let scatter: Double
    /// The given errors are used as they are; false when none were given or they are smaller than the scatter allows.
    let errorsHold: Bool
    /// How many times larger the scatter is than the given errors, when they do not hold.
    private(set) var errorsTooSmallBy: Double?
    private var models: [Model] = []

    /// Whether the quantity can have a part that does not depend on the angle.
    var constant: Bool { halfTurn != .opposite }
    /// Values beyond the constant part: what all parameters together can use up.
    var freedom: Int { used.count - (constant ? 1 : 0) }

    var seen: [Int] { candidates.filter { visible[$0] != 0 } }

    init(_ points: [SymmetryInput.Point], halfTurn: SymmetryInput.HalfTurn? = nil) {
        self.init(points, halfTurn: halfTurn, errorsHold: points.allSatisfy { $0.error != nil })
        guard errorsHold, let times = misfit() else { return }
        self = SymmetryEvidence(points, halfTurn: halfTurn, errorsHold: false)
        errorsTooSmallBy = times
    }

    private init(_ points: [SymmetryInput.Point], halfTurn: SymmetryInput.HalfTurn?, errorsHold: Bool) {
        self.points = points
        self.halfTurn = halfTurn
        let constantPart = halfTurn != .opposite, turn = halfTurn == nil ? 360.0 : 180.0
        let candidates = halfTurn?.folds ?? Self.rotations
        self.candidates = candidates
        self.turn = turn
        self.errorsHold = errorsHold
        let repeats = Dictionary(grouping: points, by: \.key)
        let keys = repeats.keys.sorted()
        let single = keys.compactMap { repeats[$0] }.map { Self.oneValue(of: $0, errorsHold: errorsHold) }
        used = single
        let weights = single.map { 1 / ($0.error ?? 1) }
        let values = zip(single, weights).map { $0.value * $1 }
        angles = keys.map { Double($0) / 1000 }
        let gaps = zip(angles, angles.dropFirst()).map { $1 - $0 } + [(angles.first ?? 0) + turn - (angles.last ?? 0)]
        arc = turn - (gaps.max() ?? turn)
        mean = constantPart ? SymmetryFit.dot(values, weights) / SymmetryFit.dot(weights, weights) : 0
        let centred = zip(values, weights).map { [mean] in $0 - mean * $1 }
        scatter = SymmetryFit.dot(centred, centred)

        // Every column without its constant part; a model adds its columns to those of the model without its last fold order.
        let size = SymmetryFit.dot(weights, weights).squareRoot()
        let constant = constantPart ? [weights.map { $0 / size }] : []
        func grown(_ basis: [[Double]], by fold: Int) -> [[Double]] {
            var basis = basis
            for wave in [cos, sin] as [(Double) -> Double] {
                let column = zip(single, weights).map { wave(Double(fold) * $0.angleDeg * .pi / 180) * $1 }
                let rest = SymmetryFit.orthogonal(column, to: constant + basis).rest
                let length = SymmetryFit.dot(rest, rest).squareRoot()
                if length > 1e-6 * size { basis.append(rest.map { $0 / length }) }
            }
            return basis
        }
        visible = Dictionary(uniqueKeysWithValues: candidates.map { ($0, grown([], by: $0).count) })
        var built: [Model] = [Model(folds: [], rank: 0, explained: 0, basis: [])]
        var layer = built
        for _ in candidates {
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
        for index in models.indices where models[index].probability > 1e-9 {
            let powers = fit(models[index].folds).powers
            models[index].main = zip(models[index].folds, powers).first { $0.1 >= Self.mainShare * powers.reduce(0, +) }?.0
        }
    }

    /// The best fit of these fold orders to one value for each angle.
    func fit(_ folds: [Int]) -> SymmetryFit { SymmetryFit(used, folds: folds, constant: constant) }

    /// The value of one angle. Errors that hold shrink with every repeat; otherwise each angle counts the same, however often it
    /// was measured.
    private static func oneValue(of repeats: [SymmetryInput.Point], errorsHold: Bool) -> SymmetryInput.Point {
        guard repeats.count > 1, var mean = repeats.first else { return repeats[0] }
        let weights = repeats.map { 1 / (($0.error ?? 1) * ($0.error ?? 1)) }, total = weights.reduce(0, +)
        mean.value = zip(repeats, weights).reduce(0) { $0 + $1.0.value * $1.1 } / total
        mean.source = nil
        if mean.error != nil {
            mean.error = errorsHold ? 1 / total.squareRoot() : (repeats.reduce(0) { $0 + pow($1.error ?? 0, 2) } / Double(repeats.count)).squareRoot()
        }
        return mean
    }

    /// How many times larger than the given errors the scatter is, among the repeats of one angle or of the angles around the
    /// likeliest model; nil when they agree.
    private func misfit() -> Double? {
        func excess(_ squares: Double, _ freedom: Int) -> Double? {
            freedom > 0 && AnalysisNumbers.chiSquareTail(squares, freedom: freedom) < 0.01 ? (squares / Double(freedom)).squareRoot() : nil
        }
        let means = Dictionary(uniqueKeysWithValues: used.map { ($0.key, $0.value) })
        let within = points.reduce(0) { $0 + pow(($1.value - (means[$1.key] ?? $1.value)) / ($1.error ?? 1), 2) }
        let around = models.max { $0.probability < $1.probability }.flatMap { excess(max(scatter - $0.explained, 0), freedom - $0.rank) }
        return [excess(within, points.count - used.count), around].compactMap { $0 }.max()
    }

    private mutating func weigh() {
        let sameSize = Dictionary(grouping: models, by: \.folds.count).mapValues { Double($0.count) }
        let flat = scatter <= 1e-20 * used.reduce(0) { $0 + pow($1.value / ($1.error ?? 1), 2) }
        let logs = models.map { model -> Double in
            let start = log(Self.startWeight[model.folds.count] / (sameSize[model.folds.count] ?? 1))
            if model.rank == 0 { return start }
            if errorsHold { return start + SymmetryStatistics.logEvidence(parameters: model.rank, chiSquare: model.explained) }
            guard model.rank < freedom, !flat else { return start }
            return start + SymmetryStatistics.logEvidence(freedom: freedom, parameters: model.rank, explained: min(model.explained / scatter, 1 - 1e-9))
        }
        let largest = logs.max() ?? 0
        let total = logs.reduce(0) { $0 + exp($1 - largest) }
        for index in models.indices { models[index].probability = exp(logs[index] - largest) / total }
    }

    /// Probability that the values do not depend on the angle.
    var flat: Double { models.first { $0.folds.isEmpty }?.probability ?? 0 }

    /// Probability that a fold order is among those in the data.
    func present(_ fold: Int) -> Double { models.reduce(0) { $0 + ($1.folds.contains(fold) ? $1.probability : 0) } }

    /// Probability that every part of the data repeats with this fold order: 6-fold and 3-fold together repeat with 3, 2-fold and
    /// 3-fold together only with a whole turn.
    func exactly(_ fold: Int) -> Double { models.reduce(0) { $0 + (!$1.folds.isEmpty && Self.common($1.folds) % fold == 0 ? $1.probability : 0) } }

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

    /// Whether these fold orders alone leave no more than the given errors allow.
    func explains(_ fit: SymmetryFit) -> Bool {
        !errorsHold || fit.freedom < 1 || AnalysisNumbers.chiSquareTail(fit.remaining, freedom: fit.freedom) >= 0.01
    }

    /// Variance of a value of weight 1 beside a fit.
    func noise(of fit: SymmetryFit) -> Double {
        errorsHold ? 1 : fit.remaining / Double(max(fit.freedom, 1))
    }
}
