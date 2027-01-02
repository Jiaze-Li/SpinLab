import Foundation

/// Which angles to measure next: repeats of doubtful ones, and new ones that separate the answers still open.
struct SymmetryNextAngles: Codable, Equatable, Sendable {
    var repeated: [Double]
    var new: [Double]

    /// Devices usually sit on a grid of 30°; the finer one is used when that is full.
    private static let grids = [30, 15]

    init(_ analysis: SymmetryAnalysis, measured points: [SymmetryInput.Point]) {
        repeated = []
        new = []
        guard analysis.verdict.state != .conclusion else { return }
        let doubtful = analysis.suspects.map { Double($0.point.key) / 1000 } + analysis.disputed + (analysis.verdict.pivot.map { [$0] } ?? [])
        repeated = Set(doubtful).sorted()

        let evidence = analysis.evidence
        let open = SymmetryEvidence.candidates.filter { evidence.visible[$0] == 0 || evidence.support($0) >= 0.05 || evidence.present($0) >= 0.05 }
        let answers = evidence.likeliest(6).map { ($0.probability, SymmetryFit(evidence.points, folds: $0.folds)) }
        let weight = evidence.points.reduce(0) { $0 + pow(1 / ($1.error ?? 1), 2) } / Double(evidence.points.count)
        let unit = evidence.scatter / Double(max(evidence.points.count - 1, 1)) / weight
        var taken = Set(points.map(\.key))
        var angles = Set(points.map(\.key)).sorted().map { Double($0) / 1000 }
        for _ in 0..<min(3, max(2, 6 - evidence.angles.count)) {
            for grid in Self.grids {
                let free = stride(from: 0, to: 360, by: grid).filter { !taken.contains($0 * 1000) }
                guard !free.isEmpty else { continue }
                let before = Self.determined(open, angles: angles)
                // Most fold orders made visible or told apart, then the largest disagreement between the answers.
                let scored = free.map { angle -> (gain: Int, spread: Double, angle: Int) in
                    let expected = answers.map { ($0.0, $0.1.expected(at: Double(angle)).value) }
                    let total = expected.reduce(0) { $0 + $1.0 }, mean = expected.reduce(0) { $0 + $1.0 * $1.1 } / total
                    let spread = expected.reduce(0) { $0 + $1.0 * pow($1.1 - mean, 2) } / total / (unit > 0 ? unit : 1)
                    return (Self.determined(open, angles: angles + [Double(angle)]) - before, (min(spread, 9) * 1e6).rounded(), angle)
                }
                guard let best = scored.max(by: { ($0.gain, $0.spread, -$0.angle) < ($1.gain, $1.spread, -$1.angle) }) else { continue }
                new.append(Double(best.angle))
                angles.append(Double(best.angle))
                taken.insert(best.angle * 1000)
                break
            }
        }
        new.sort()
    }

    /// How many parameters of the open fold orders these angles determine, one by one and in pairs.
    private static func determined(_ folds: [Int], angles: [Double]) -> Int {
        folds.enumerated().reduce(0) { sum, item in
            sum + SymmetryFit.rank([item.element], angles: angles)
                + folds.dropFirst(item.offset + 1).reduce(0) { $0 + SymmetryFit.rank([item.element, $1], angles: angles) }
        }
    }
}
