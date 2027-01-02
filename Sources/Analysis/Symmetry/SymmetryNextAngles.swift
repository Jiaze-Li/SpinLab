import Foundation

/// Which angles to measure next: repeats of doubtful ones, and new ones that separate the answers still open. With a rule for half
/// a turn a new angle is a new direction below 180°, never the other side of a measured one.
struct SymmetryNextAngles: Codable, Equatable, Sendable {
    var repeated: [Double]
    var new: [Double]
    /// true when every direction of the usual grid is measured and no error was given: knowing how well each value repeats
    /// comes before finer angles.
    var errorsFirst: Bool?

    /// Devices usually sit on a grid of 30°; the finer one is used when that is full.
    private static let grids = [30, 15]

    /// `points` as the analysis got them.
    init(_ analysis: SymmetryAnalysis, measured points: [SymmetryInput.Point], halfTurn: SymmetryInput.HalfTurn?) {
        repeated = []
        new = []
        guard analysis.verdict.state != .conclusion else { return }
        let doubtful = Set((analysis.disputed + (analysis.verdict.pivot.map { [$0] } ?? [])).map { Int(($0 * 1000).rounded()) })
        let again = points.filter { doubtful.contains($0.key) } + analysis.suspects.map(\.point)
        repeated = Set(again.map { $0.measured(halfTurn).angleDeg }).sorted()

        let evidence = analysis.evidence
        let open = evidence.candidates.filter { evidence.visible[$0] == 0 || evidence.support($0) >= 0.05 || evidence.present($0) >= 0.05 }
        let answers = evidence.likeliest(6).map { ($0.probability, evidence.fit($0.folds)) }
        let weight = evidence.used.reduce(0) { $0 + pow(1 / ($1.error ?? 1), 2) } / Double(evidence.used.count)
        let unit = evidence.scatter / Double(max(evidence.freedom, 1)) / weight
        var taken = Set(points.map(\.key))
        var angles = taken.sorted().map { Double($0) / 1000 }
        func free(_ grid: Int) -> [Int] { stride(from: 0, to: Int(evidence.turn), by: grid).filter { !taken.contains($0 * 1000) } }
        guard let grid = Self.grids.first(where: { !free($0).isEmpty }) else { return }
        errorsFirst = grid != Self.grids[0] && points.contains { $0.error == nil } ? true : nil
        for _ in 0..<min(3, max(2, 6 - evidence.angles.count)) {
            let before = Self.determined(open, angles: angles, constant: evidence.constant)
            // Most fold orders made visible or told apart, then the largest disagreement between the answers.
            let scored = free(grid).map { angle -> (gain: Int, spread: Double, angle: Int) in
                let expected = answers.map { ($0.0, $0.1.expected(at: Double(angle)).value) }
                let total = expected.reduce(0) { $0 + $1.0 }, mean = expected.reduce(0) { $0 + $1.0 * $1.1 } / total
                let spread = expected.reduce(0) { $0 + $1.0 * pow($1.1 - mean, 2) } / total / (unit > 0 ? unit : 1)
                let gain = Self.determined(open, angles: angles + [Double(angle)], constant: evidence.constant) - before
                return (gain, (min(spread, 9) * 1e6).rounded(), angle)
            }
            guard let best = scored.max(by: { ($0.gain, $0.spread, -$0.angle) < ($1.gain, $1.spread, -$1.angle) }) else { break }
            new.append(Double(best.angle))
            angles.append(Double(best.angle))
            taken.insert(best.angle * 1000)
        }
        new.sort()
    }

    /// How many parameters of the open fold orders these angles determine, one by one and in pairs.
    private static func determined(_ folds: [Int], angles: [Double], constant: Bool) -> Int {
        folds.enumerated().reduce(0) { sum, item in
            sum + SymmetryFit.rank([item.element], angles: angles, constant: constant)
                + folds.dropFirst(item.offset + 1).reduce(0) { $0 + SymmetryFit.rank([item.element, $1], angles: angles, constant: constant) }
        }
    }
}
