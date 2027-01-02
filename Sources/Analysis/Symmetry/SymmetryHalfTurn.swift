import AnalysisCommon
import Foundation

/// What follows from the rule for half a turn: the fold orders it leaves, and one place for every direction. The 180° to 360°
/// half says nothing new then: its points are further values of the directions below 180°, never further directions.
extension SymmetryInput.HalfTurn {
    /// An even fold order repeats with half a turn, an odd one changes its sign.
    var folds: [Int] { SymmetryEvidence.rotations.filter { ($0 % 2 == 0) == (self == .same) } }

    var sign: Double { self == .same ? 1 : -1 }

    /// The points with every angle below 180°, in the order of `SymmetryInput.checked`.
    func folded(_ points: [SymmetryInput.Point]) -> [SymmetryInput.Point] {
        points.map { point in
            var point = point
            point.turned = point.key >= 180_000
            point.angleDeg = Double(point.key % 180_000) / 1000
            if point.turned { point.value *= sign }
            return point
        }.sorted(by: SymmetryInput.inOrder)
    }
}

extension SymmetryInput.Point {
    /// As it was given, in thousandths of a degree on one turn.
    func measured(_ rule: SymmetryInput.HalfTurn?) -> (angleDeg: Double, value: Double) {
        guard turned, let rule else { return (Double(key) / 1000, value) }
        return (Double(key + 180_000) / 1000, value * rule.sign)
    }
}

/// What the points say about the rule and about the devices, which no fit can: values of one direction that should agree.
struct SymmetryDirections {
    /// Two measured angles half a turn apart.
    struct Opposite: Codable, Equatable, Sendable {
        var angleDeg: Double
        var value: Double
        var oppositeDeg: Double
        var oppositeValue: Double
        /// Whether they are what the rule says, as closely as repeats have to agree.
        var agree: Bool
    }

    struct Devices: Codable, Equatable, Sendable {
        /// Directions that were measured on one device only.
        var single: [Double]
        /// The largest difference between two devices of one direction, and where; nil when no direction has two.
        var largestDifference: Double?
        var atDeg: Double?
        /// The distance between the directions, to compare it with.
        var betweenDirections: Double
    }

    private(set) var opposites: [Opposite]?
    private(set) var devices: Devices?

    /// `points` on half a turn when there is a rule.
    init(_ points: [SymmetryInput.Point], halfTurn: SymmetryInput.HalfTurn?, range: Double) {
        let directions = Dictionary(grouping: points, by: \.key).sorted { $0.key < $1.key }
        if let halfTurn {
            let pairs = directions.compactMap { key, values -> Opposite? in
                guard let here = Self.mean(values.filter { !$0.turned }), let there = Self.mean(values.filter(\.turned)) else { return nil }
                return Opposite(
                    angleDeg: Double(key) / 1000, value: AnalysisNumbers.rounded(here.value),
                    oppositeDeg: Double(key + 180_000) / 1000, oppositeValue: AnalysisNumbers.rounded(there.value * halfTurn.sign),
                    agree: abs(here.value - there.value) <= SymmetryAnalysis.allowed(here, there, range: range)
                )
            }
            opposites = pairs.isEmpty ? nil : pairs
        }
        guard points.allSatisfy({ $0.device != nil }) else { return }
        let means = directions.compactMap { Self.mean($0.value)?.value }
        var found = Devices(single: [], betweenDirections: AnalysisNumbers.rounded((means.max() ?? 0) - (means.min() ?? 0)))
        for (key, values) in directions {
            let devices = Dictionary(grouping: values, by: \.device).compactMap { Self.mean($0.value)?.value }
            guard devices.count > 1, let lowest = devices.min(), let highest = devices.max() else {
                found.single.append(Double(key) / 1000)
                continue
            }
            let difference = AnalysisNumbers.rounded(highest - lowest)
            if difference > found.largestDifference ?? -1 { (found.largestDifference, found.atDeg) = (difference, Double(key) / 1000) }
        }
        devices = found
    }

    private static func mean(_ points: [SymmetryInput.Point]) -> SymmetryInput.Point? {
        guard var mean = points.first else { return nil }
        mean.value = points.reduce(0) { $0 + $1.value } / Double(points.count)
        if mean.error != nil { mean.error = points.reduce(0) { $0 + pow($1.error ?? 0, 2) }.squareRoot() / Double(points.count) }
        return mean
    }
}
