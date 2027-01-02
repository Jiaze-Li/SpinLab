import Foundation

/// Default replaceable scoring strategy: four smooth physics sub-scores combined via geometric mean with a small
/// monotonic bonus for multi-temperature consistency, avoiding hard SNR/percentage cliff cutoffs (#1138).
struct PhysicsBottleneckScoringStrategy: HigherOrderScoringStrategy {
    static let name = "bottleneck"
    static let summary = "geometric mean of smooth effect, significance, 1ω flatness and loop quality sub-scores"

    // Fixed physics priors validated on #1119 (zero fitted weights to avoid overfitting small sample sets).
    private static let effectKnee = 0.30
    private static let effectWidth = 0.12
    private static let significanceKnee = 2.0
    private static let significanceWidth = 0.45
    private static let controlKnee = 0.10
    private static let controlWidth = 0.04
    private static let snrKnee = 8.0
    private static let snrWidth = 0.35
    private static let evenKnee = 1.0
    private static let evenWidth = 0.35
    private static let openLoopQualityPenalty = 0.25
    private static let maxMultiTempBonus = 0.05

    func scoreGroup(_ metrics: HigherOrderGroupMetrics) -> HigherOrderGroupScore {
        let effect = Self.sigmoid((metrics.deltaMin - Self.effectKnee) / Self.effectWidth)
        let significance = Self.sigmoid((log1p(max(metrics.differenceInErrors, 0)) - log1p(Self.significanceKnee)) / Self.significanceWidth)
        let controlFlatness = Self.sigmoid((Self.controlKnee - metrics.controlDiffMax) / Self.controlWidth)
        let snrScore = Self.sigmoid((log1p(max(metrics.strongestSNR, 0)) - log1p(Self.snrKnee)) / Self.snrWidth)
        let evenScore = Self.sigmoid((Self.evenKnee - metrics.evenRatio) / Self.evenWidth)
        let qualityBase = (snrScore * evenScore).squareRoot()
        let quality = metrics.hasHFE ? qualityBase : qualityBase * Self.openLoopQualityPenalty

        let core = pow(max(effect * significance * controlFlatness * quality, 0), 0.25)
        let breakdown = HigherOrderScoreBreakdown(
            effect: effect,
            significance: significance,
            controlFlatness: controlFlatness,
            quality: quality,
            multiTemperatureFactor: 1.0
        )
        let strong = metrics.hasHFE
            && metrics.deltaMin >= 0.30
            && metrics.controlDiffMax <= 0.12
            && metrics.differenceInErrors >= 1.0
            && metrics.strongestSNR >= 6.0
            && metrics.evenRatio <= 1.2
        return HigherOrderGroupScore(
            score: min(100, max(0, 100 * core)),
            breakdown: breakdown,
            temperatureK: metrics.temperatureK,
            isStrongSupport: strong
        )
    }

    func aggregateSample(_ groupScores: [HigherOrderGroupScore]) -> (score: Double, breakdown: HigherOrderScoreBreakdown) {
        guard let best = groupScores.max(by: { $0.score < $1.score }) else {
            return (0, HigherOrderScoreBreakdown(effect: 0, significance: 0, controlFlatness: 0, quality: 0, multiTemperatureFactor: 1))
        }
        let strongTemps = Set(groupScores.filter(\.isStrongSupport).map { $0.temperatureK.rounded() }).count
        let factor = 1.0 + Self.maxMultiTempBonus * Double(min(max(strongTemps - 1, 0), 3)) / 3.0
        var breakdown = best.breakdown
        breakdown.multiTemperatureFactor = factor
        return (min(100, max(0, best.score * factor)), breakdown)
    }

    private static func sigmoid(_ x: Double) -> Double {
        if x >= 0 {
            let z = exp(-min(x, 60))
            return 1 / (1 + z)
        }
        let z = exp(max(x, -60))
        return z / (1 + z)
    }
}
