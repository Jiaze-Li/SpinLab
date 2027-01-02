import Foundation
import SpinLabCore

/// `scorehigher(2w, 3w[, strategy[, threshold]])`: 3-way structural partition (`notMultiAngle`, `needsRemeasurement`,
/// `evaluable`) plus continuous scoring via a replaceable `HigherOrderScoringStrategy` (#1138).
struct ScoreHigherCondition: ScreeningCondition {
    static var forms: [(name: String, usage: String)] {
        let strategies = HigherOrderScoringStrategies.all.map { "\($0.name) (\($0.summary))" }.joined(separator: ", ")
        return [(
            name: "scorehigher",
            usage: "scorehigher(2w, 3w, bottleneck, 50) = partitions into notMultiAngle/needsRemeasurement/evaluable and scores aligned multi-angle groups on 0-100 using a replaceable strategy: \(strategies)"
        )]
    }

    private static let scaleStep = 2.8...3.4
    private static let largestReportedErrors = 99.0
    private static let defaultThreshold = 50.0

    private let harmonics: [Int]
    private let strategy: any HigherOrderScoringStrategy
    private let strategyName: String
    private let threshold: Double

    /// Direct initializer for injecting a custom `HigherOrderScoringStrategy` without changing `ScreeningEngine`.
    init(harmonics: [Int], strategy: any HigherOrderScoringStrategy, threshold: Double = 50) {
        self.harmonics = harmonics
        self.strategy = strategy
        self.strategyName = type(of: strategy).name
        self.threshold = threshold
    }

    init(name: String, arguments: [String]) throws {
        let usage = AppError.validation(
            "\(name) takes 2w, 3w or both, then optional strategy name (for example bottleneck) and optional threshold in (0, 100]"
        )
        let split = arguments.firstIndex { !"wω".contains($0.last ?? " ") } ?? arguments.count
        let parsedHarmonics = try arguments[..<split].map { try ScreeningConditions.harmonic($0, in: name) }
        guard !parsedHarmonics.isEmpty, !parsedHarmonics.contains(1), Set(parsedHarmonics).count == parsedHarmonics.count else {
            throw usage
        }
        let tail = Array(arguments[split...])
        if tail.isEmpty {
            self.init(harmonics: parsedHarmonics, strategy: HigherOrderScoringStrategies.defaultStrategy, threshold: Self.defaultThreshold)
            return
        }
        guard tail.count <= 2, let chosen = HigherOrderScoringStrategies.make(named: tail[0]) else { throw usage }
        if tail.count == 2 {
            guard let value = Double(tail[1]), value > 0, value <= 100, value.isFinite else { throw usage }
            self.init(harmonics: parsedHarmonics, strategy: chosen, threshold: value)
        } else {
            self.init(harmonics: parsedHarmonics, strategy: chosen, threshold: Self.defaultThreshold)
        }
    }

    var text: String {
        "scorehigher(\(harmonics.map { "\($0)w" }.joined(separator: ", ")), \(strategyName), \(String(format: "%g", threshold)))"
    }

    func judge(_ group: ScreeningGroup, of sample: [ScreeningGroup]) -> ScreeningFinding {
        var finding = ScreeningFinding(condition: text, verdict: .cannotJudge, because: "")
        finding.strategy = strategyName

        // 1. Structural partition across the whole Sample (independent of any numerical threshold).
        let sampleAngles = Set(sample.flatMap(\.values).compactMap(\.angleDeg))
        if sampleAngles.count <= 1 {
            finding.verdict = .no
            finding.bucket = .notMultiAngle
            finding.because = sampleAngles.isEmpty
                ? "no angle can be read from the device names"
                : "only one angle was measured across the Sample"
            return finding
        }

        let leftOut = sample.reduce(into: Set<Double>()) { $0.formUnion(otherScale($1)) }
        let sampleHasEvaluableGroup = sample.contains { candidate in
            hasComparablePair(in: candidate, leftOut: leftOut)
        }

        let onScale = group.loops.filter { loop in loop.angleDeg.map { !leftOut.contains($0) } ?? false }
        let reversed = oppositeSign(onScale)
        let loops = onScale.filter { loop in loop.angleDeg.map { !reversed.contains($0) } ?? false }
        let controlByAngle = Dictionary(grouping: loops.filter { $0.harmonic == 1 && $0.angleDeg != nil }, by: { $0.angleDeg ?? 0 })

        var scored: [(score: HigherOrderGroupScore, metrics: HigherOrderGroupMetrics)] = []
        for n in harmonics {
            let higherByAngle = Dictionary(grouping: loops.filter { $0.harmonic == n && $0.angleDeg != nil }, by: { $0.angleDeg ?? 0 })
            let shared = Set(higherByAngle.keys).intersection(controlByAngle.keys)
            guard shared.count >= 2 else { continue }
            let hi = higherByAngle.filter { shared.contains($0.key) }
            let one = controlByAngle.filter { shared.contains($0.key) }
            guard let metrics = Self.metrics(harmonic: n, temperatureK: group.temperatureK, higher: hi, control: one) else { continue }
            scored.append((strategy.scoreGroup(metrics), metrics))
        }

        guard let best = scored.max(by: { $0.score.score < $1.score.score }) else {
            finding.verdict = .cannotJudge
            if sampleHasEvaluableGroup {
                finding.nothingToCompare = true
                finding.because = "no aligned multi-angle 1ω and higher-harmonic pair in this group"
            } else {
                finding.bucket = .needsRemeasurement
                let groupAngles = Set(group.values.compactMap(\.angleDeg))
                let has1w = group.values.contains { $0.harmonic == 1 }
                let hasHigher = group.values.contains { harmonics.contains($0.harmonic) }
                if groupAngles.count >= 2 && !has1w && hasHigher {
                    finding.because = "multiple angles measured, but 1ω control was not recorded"
                } else {
                    finding.because = "multiple angles measured, but no condition aligns >=2 angles with 1ω and higher harmonics"
                }
            }
            return finding
        }

        finding.bucket = .evaluable
        finding.score = best.score.score
        finding.scoreBreakdown = best.score.breakdown
        finding.differenceInErrors = best.metrics.differenceInErrors
        finding.loops = loops
        finding.verdict = best.score.score >= threshold ? .yes : .no
        var reason = String(
            format: "score %.1f/100 (%dω differs %.0f%% HFE / %.0f%% WA, %.1fσ, 1ω %.0f%%, SNR %.1f%@)",
            best.score.score,
            best.metrics.harmonic,
            best.metrics.deltaHFE * 100,
            best.metrics.deltaWA * 100,
            best.metrics.differenceInErrors,
            best.metrics.controlDiffMax * 100,
            best.metrics.strongestSNR,
            best.metrics.hasHFE ? "" : ", open/no HFE"
        )
        for (angles, why) in [(leftOut, "about three times apart"), (reversed, "of opposite sign")] where !angles.isEmpty {
            reason += " (left out, 1ω \(why): \(angles.sorted().map { String(format: "%g°", $0) }.joined(separator: ", ")))"
        }
        finding.because = reason
        return finding
    }

    // MARK: Helpers (aligned with HigherOnlyCondition)

    private func hasComparablePair(in group: ScreeningGroup, leftOut: Set<Double>) -> Bool {
        let onScale = group.loops.filter { loop in loop.angleDeg.map { !leftOut.contains($0) } ?? false }
        let reversed = oppositeSign(onScale)
        let loops = onScale.filter { loop in loop.angleDeg.map { !reversed.contains($0) } ?? false }
        let oneAngles = Set(loops.filter { $0.harmonic == 1 }.compactMap(\.angleDeg))
        guard oneAngles.count >= 2 else { return false }
        return harmonics.contains { n in
            let hiAngles = Set(loops.filter { $0.harmonic == n }.compactMap(\.angleDeg))
            return hiAngles.intersection(oneAngles).count >= 2
        }
    }

    private func otherScale(_ group: ScreeningGroup) -> [Double] {
        let one = Dictionary(grouping: group.loops.filter { $0.harmonic == 1 && $0.angleDeg != nil && $0.quality.hfe != nil }, by: { $0.angleDeg ?? 0 })
        let means = one.mapValues { loops in
            loops.compactMap(\.quality.hfe).reduce(0) { $0 + abs($1) } / Double(loops.count)
        }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        for at in means.indices.dropFirst() where means[at - 1].value > 0 && Self.scaleStep.contains(means[at].value / means[at - 1].value) {
            let small = means[..<at], large = means[at...]
            return (small.count < large.count ? small : large).map(\.key)
        }
        return []
    }

    private func oppositeSign(_ loops: [ScreeningLoop]) -> Set<Double> {
        let one = Dictionary(grouping: loops.filter { $0.harmonic == 1 && $0.angleDeg != nil && $0.quality.hfe != nil }, by: { $0.angleDeg ?? 0 })
        let sums = one.mapValues { $0.compactMap(\.quality.hfe).reduce(0, +) }
        let positive = Set(sums.filter { $0.value > 0 }.keys), negative = Set(sums.filter { $0.value < 0 }.keys)
        return positive.count == negative.count ? [] : positive.count < negative.count ? positive : negative
    }

    // MARK: Score of a Sample

    /// Scores of several `scorehigher` of one question count together.
    func score(_ groups: [ScreeningSampleResult.Group], tested: [ScreeningSampleResult.Group]) -> ScreeningScore? {
        let findings = groups.flatMap(\.findings)
        guard findings.contains(where: { $0.strategy != nil }) else { return nil }
        let scored = tested.flatMap { group in
            group.findings.compactMap { finding -> HigherOrderGroupScore? in
                guard let score = finding.score, let breakdown = finding.scoreBreakdown else { return nil }
                let strong = (finding.differenceInErrors ?? 0) >= 1.0
                    && breakdown.effect >= 0.5
                    && breakdown.controlFlatness >= 0.37
                    && breakdown.quality >= 0.25
                return HigherOrderGroupScore(score: score, breakdown: breakdown, temperatureK: group.temperatureK, isStrongSupport: strong)
            }
        }
        guard !scored.isEmpty else {
            return ScreeningScore(bucket: findings.compactMap(\.bucket).first ?? .needsRemeasurement, strategy: strategyName)
        }
        let whole = strategy.aggregateSample(scored)
        return ScreeningScore(score: whole.score, breakdown: whole.breakdown, bucket: .evaluable, strategy: strategyName)
    }

    private static func metrics(
        harmonic: Int,
        temperatureK: Double,
        higher: [Double: [ScreeningLoop]],
        control: [Double: [ScreeningLoop]]
    ) -> HigherOrderGroupMetrics? {
        func median(_ values: [Double]) -> Double {
            let s = values.sorted()
            let mid = s.count / 2
            return s.count.isMultiple(of: 2) ? (s[mid - 1] + s[mid]) / 2 : s[mid]
        }
        func relDiff(_ values: [Double]) -> Double {
            guard let hi = values.max(), let lo = values.min() else { return 0 }
            let denom = max(abs(hi), abs(lo))
            return denom > 0 ? (hi - lo) / denom : 0
        }

        let hiWA = higher.values.map { median($0.map(\.waOhm)) }
        let oneWA = control.values.map { median($0.map(\.waOhm)) }
        let deltaWA = relDiff(hiWA)
        let ctrlWA = relDiff(oneWA)

        let hiHFEEntries: [(val: Double, err: Double)] = higher.values.compactMap { loops in
            let vals = loops.compactMap(\.quality.hfe)
            guard !vals.isEmpty else { return nil }
            let errs = loops.compactMap(\.quality.hfeError)
            let err = errs.isEmpty ? 0 : median(errs) / Double(errs.count).squareRoot()
            return (median(vals), err)
        }
        let oneHFE = control.values.compactMap { loops -> Double? in
            let vals = loops.compactMap(\.quality.hfe)
            return vals.isEmpty ? nil : median(vals)
        }
        let ctrlHFE = oneHFE.count >= 2 ? relDiff(oneHFE) : ctrlWA

        let hasHFE = hiHFEEntries.count >= 2
        let deltaHFE: Double
        let zErrors: Double
        if hasHFE, let lo = hiHFEEntries.min(by: { $0.val < $1.val }), let hi = hiHFEEntries.max(by: { $0.val < $1.val }) {
            deltaHFE = relDiff(hiHFEEntries.map(\.val))
            let combined = hypot(hi.err, lo.err)
            let gap = max(0, hi.val - lo.val)
            zErrors = combined > 0 ? min(gap / combined, Self.largestReportedErrors) : (gap > 0 ? Self.largestReportedErrors : 0)
        } else {
            // Open/unfitted loops keep a fallback metric for diagnostics while `hasHFE = false` applies the penalty.
            deltaHFE = deltaWA
            zErrors = 0
        }

        let angleStats = higher.values.map { loops -> (snr: Double, evenRatio: Double) in
            let rep = loops.max { a, b in
                let sa = (a.quality.noise ?? 0) > 0 ? abs(a.waOhm) / (a.quality.noise ?? 1) : 0
                let sb = (b.quality.noise ?? 0) > 0 ? abs(b.waOhm) / (b.quality.noise ?? 1) : 0
                return sa < sb
            }!
            let mag = abs(rep.waOhm)
            let noise = rep.quality.noise ?? 0
            let snr = noise > 0 ? mag / noise : (mag > 0 ? 99 : 0)
            let evenRatio = mag > 0 ? (rep.quality.even ?? 0) / mag : 10
            return (snr, evenRatio)
        }
        let strongest = angleStats.max { $0.snr < $1.snr } ?? (0, 10)

        return HigherOrderGroupMetrics(
            harmonic: harmonic,
            temperatureK: temperatureK,
            deltaHFE: deltaHFE,
            deltaWA: deltaWA,
            deltaMin: min(deltaHFE, deltaWA),
            differenceInErrors: zErrors,
            controlDiffMax: max(ctrlHFE, ctrlWA),
            strongestSNR: strongest.snr,
            evenRatio: strongest.evenRatio,
            hasHFE: hasHFE
        )
    }
}
