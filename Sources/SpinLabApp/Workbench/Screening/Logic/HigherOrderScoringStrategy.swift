import Foundation

/// Three-way structural partition for higher-order AHE screening, independent of numerical thresholds.
package enum ScreeningBucket: String, Codable, Equatable, Sendable {
    case evaluable
    case needsRemeasurement
    case notMultiAngle
}

/// Extracted comparison metrics for one harmonic within one aligned (T, I, f) group.
struct HigherOrderGroupMetrics: Sendable {
    var harmonic: Int
    var temperatureK: Double
    var deltaHFE: Double
    var deltaWA: Double
    var deltaMin: Double
    var differenceInErrors: Double
    var controlDiffMax: Double
    var strongestSNR: Double
    var evenRatio: Double
    var hasHFE: Bool
}

/// Interpretable sub-scores (each in 0...1, plus multi-temperature multiplier) explaining a sample's rank.
package struct HigherOrderScoreBreakdown: Codable, Equatable, Sendable {
    package var effect: Double
    package var significance: Double
    package var controlFlatness: Double
    package var quality: Double
    package var multiTemperatureFactor: Double
}

/// Score returned by a `HigherOrderScoringStrategy` for one (group, harmonic) candidate.
struct HigherOrderGroupScore: Sendable {
    var score: Double
    var breakdown: HigherOrderScoreBreakdown
    var temperatureK: Double
    var isStrongSupport: Bool
}

/// Replaceable scoring algorithm for higher-order AHE angle dependence. Add a conforming type and list it in
/// `HigherOrderScoringStrategies.all` to swap or upgrade scoring without changing `ScreeningEngine` or publishing.
protocol HigherOrderScoringStrategy: Sendable {
    /// Short identifier used in `scorehigher(..., <name>)` and stored in screening results.
    static var name: String { get }
    /// One-line description of what this strategy computes.
    static var summary: String { get }
    /// Default initializer used by `HigherOrderScoringStrategies.make(named:)`.
    init()
    /// Scores one aligned (T, I, f, harmonic) group on 0...100.
    func scoreGroup(_ metrics: HigherOrderGroupMetrics) -> HigherOrderGroupScore
    /// Aggregates all scored groups of one Sample into a single Sample score on 0...100.
    func aggregateSample(_ groupScores: [HigherOrderGroupScore]) -> (score: Double, breakdown: HigherOrderScoreBreakdown)
}

/// Registry of available replaceable higher-order AHE scoring strategies.
enum HigherOrderScoringStrategies {
    static var all: [any HigherOrderScoringStrategy.Type] { [PhysicsBottleneckScoringStrategy.self] }
    static var defaultStrategy: any HigherOrderScoringStrategy { PhysicsBottleneckScoringStrategy() }

    static func make(named name: String) -> (any HigherOrderScoringStrategy)? {
        let key = name.lowercased()
        return all.first { $0.name.lowercased() == key }.map { $0.init() }
    }
}
