import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabScreening

/// Tests for the replaceable `HigherOrderScoringStrategy` module, 3-way structural partition, and `scorehigher` condition (#1138).
@Suite("Screening: scorehigher replaceable strategy")
struct ScoreHigherConditionTests {
    static let defaultQuestion = "scorehigher(2w, 3w)"

    func loop(
        _ harmonic: Int,
        _ angle: Double?,
        _ hfe: Double?,
        wa: Double? = nil,
        error: Double? = nil,
        noise: Double = 0.01,
        even: Double = 0,
        device: String? = nil
    ) -> ScreeningLoop {
        let value = wa ?? hfe ?? 1
        let dev = device ?? (angle.map { String(format: "%gdeg", $0) } ?? "unknown")
        return ScreeningLoop(
            harmonic: harmonic,
            device: dev,
            angleDeg: angle,
            waOhm: value,
            quality: .init(hfe: hfe, hfeError: error ?? abs(value) / 100, noise: noise, even: even),
            datasetID: UUID().uuidString,
            datasetRevision: 1
        )
    }

    func group(_ loops: [ScreeningLoop], temperature: Double = 50, current: Double = 1e-3, frequency: Double? = 317.3) -> ScreeningGroup {
        let values = loops.map {
            ScreeningValue(
                quantity: "R_AHE",
                harmonic: $0.harmonic,
                method: "HFE",
                device: $0.device,
                angleDeg: $0.angleDeg,
                value: $0.quality.hfe,
                absent: nil,
                unit: "ohm",
                datasetID: $0.datasetID,
                datasetRevision: 1
            )
        }
        return ScreeningGroup(
            temperatureK: temperature,
            currentRmsA: current,
            frequencyHz: frequency,
            values: values,
            loops: loops
        )
    }

    func judge(_ groups: [ScreeningGroup], question: ScreeningQuestion) -> ScreeningSampleResult {
        ScreeningEngine.judge(
            .init(uid: "s", name: "S", batchID: "B", substrate: "", groups: groups, unread: []),
            question: question
        )
    }

    func judge(_ groups: [ScreeningGroup], where text: String = defaultQuestion) throws -> ScreeningSampleResult {
        judge(groups, question: try ScreeningQuestion.parse(text))
    }

    var flatOne: [ScreeningLoop] { [loop(1, 0, 3.0), loop(1, 30, 3.05)] }

    // MARK: Parsing & registry

    @Test("Parses scorehigher with default strategy, explicit strategy, and threshold; rejects invalid inputs")
    func parsing() throws {
        let q1 = try ScreeningQuestion.parse("scorehigher(2w, 3w)")
        #expect(q1.conditions == ["scorehigher(2w, 3w, bottleneck, 50)"])

        let q2 = try ScreeningQuestion.parse("scorehigher(3w, bottleneck)")
        #expect(q2.conditions == ["scorehigher(3w, bottleneck, 50)"])

        let q3 = try ScreeningQuestion.parse("scorehigher(2w, 3w, bottleneck, 60)")
        #expect(q3.conditions == ["scorehigher(2w, 3w, bottleneck, 60)"])

        #expect(throws: ScreeningRefusal.self) { try ScreeningQuestion.parse("scorehigher(1w)") }
        #expect(throws: ScreeningRefusal.self) { try ScreeningQuestion.parse("scorehigher(2w, unknown)") }
        #expect(throws: ScreeningRefusal.self) { try ScreeningQuestion.parse("scorehigher(2w, bottleneck, 120)") }
        #expect(throws: ScreeningRefusal.self) { try ScreeningQuestion.parse("scorehigher(2w, bottleneck, 0)") }
    }

    // MARK: Replaceable strategy protocol

    struct ConstantStrategy: HigherOrderScoringStrategy {
        static let name = "constant_test"
        static let summary = "returns a fixed score for testing strategy replacement"
        let value: Double

        init() { self.value = 0 }
        init(value: Double) { self.value = value }

        func scoreGroup(_ metrics: HigherOrderGroupMetrics) -> HigherOrderGroupScore {
            let breakdown = HigherOrderScoreBreakdown(
                effect: value / 100,
                significance: 1,
                controlFlatness: 1,
                quality: 1,
                multiTemperatureFactor: 1
            )
            return HigherOrderGroupScore(
                score: value,
                breakdown: breakdown,
                temperatureK: metrics.temperatureK,
                isStrongSupport: false
            )
        }

        func aggregateSample(_ groupScores: [HigherOrderGroupScore]) -> (score: Double, breakdown: HigherOrderScoreBreakdown) {
            let best = groupScores.max { $0.score < $1.score }!
            return (best.score, best.breakdown)
        }
    }

    @Test("Injecting a custom HigherOrderScoringStrategy replaces scoring without touching ScreeningEngine")
    func replaceableStrategy() throws {
        let g = group(flatOne + [loop(3, 0, 2.0), loop(3, 30, 1.0)])
        let low = judge([g], question: .condition(ScoreHigherCondition(harmonics: [2, 3], strategy: ConstantStrategy(value: 12), threshold: 50)))
        let high = judge([g], question: .condition(ScoreHigherCondition(harmonics: [2, 3], strategy: ConstantStrategy(value: 88), threshold: 50)))
        #expect(low.score == 12)
        #expect(low.verdict == .no)
        #expect(low.bucket == .evaluable)
        #expect(low.strategy == "constant_test")
        #expect(high.score == 88)
        #expect(high.verdict == .yes)
        #expect(high.bucket == .evaluable)
        #expect(ScreeningEngine.ordered([low, high]).map(\.score) == [88, 12])
    }

    @Test("The reason is plain text, the same each time, with and without a closed loop")
    func reasonIsPlainText() throws {
        let closed = group(flatOne + [loop(3, 0, 2.0), loop(3, 30, 1.0)]), open = group(flatOne + [loop(3, 0, nil, wa: 2.0), loop(3, 30, nil, wa: 1.0)])
        let (first, again) = (try judge([closed]), try judge([closed]))
        let text = try #require(first.because.first)
        #expect(text.hasSuffix("SNR 200.0)"), "\(text)")
        #expect(try #require(try judge([open]).because.first).hasSuffix("SNR 200.0, open/no HFE)"))
        #expect(text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } && again.because == first.because)
    }

    // MARK: 3-way structural partition

    @Test("Samples with zero or one readable angle enter notMultiAngle and never cannotJudge")
    func notMultiAnglePartition() throws {
        let noAngle = try judge([group([loop(1, nil, 3.0), loop(3, nil, 2.0)])])
        #expect(noAngle.bucket == .notMultiAngle)
        #expect(noAngle.verdict == .no)
        #expect(noAngle.score == nil)

        let oneAngleClean = try judge([group([loop(1, 0, 3.0), loop(3, 0, 2.0)])])
        #expect(oneAngleClean.bucket == .notMultiAngle)
        #expect(oneAngleClean.verdict == .no)
        #expect(oneAngleClean.score == nil)

        let oneAngleNoisy = try judge([group([loop(1, 0, 3.0), loop(3, 0, 2.0, noise: 1.0)])])
        #expect(oneAngleNoisy.bucket == .notMultiAngle)
        #expect(oneAngleNoisy.verdict == .no)
        #expect(oneAngleNoisy.score == nil)
    }

    @Test("Samples with >=2 angles but no aligned 1ω+higher group enter needsRemeasurement")
    func needsRemeasurementPartition() throws {
        let missing1w = try judge([group([loop(3, 0, 2.0), loop(3, 30, 1.0)])])
        #expect(missing1w.bucket == .needsRemeasurement)
        #expect(missing1w.verdict == .cannotJudge)
        #expect(missing1w.score == nil)

        // Different currents at 0° and 30° -> >=2 angles total, 0 aligned groups
        let misalignedCurrent = try judge([
            group([loop(1, 0, 3.0), loop(3, 0, 2.0)], current: 1e-3),
            group([loop(1, 30, 3.0), loop(3, 30, 1.0)], current: 0.5e-3),
        ])
        #expect(misalignedCurrent.bucket == .needsRemeasurement)
        #expect(misalignedCurrent.verdict == .cannotJudge)
        #expect(misalignedCurrent.score == nil)

        // Different frequencies at 0° and 30° -> >=2 angles total, 0 aligned groups
        let misalignedFreq = try judge([
            group([loop(1, 0, 3.0), loop(3, 0, 2.0)], frequency: 317.3),
            group([loop(1, 30, 3.0), loop(3, 30, 1.0)], frequency: 17.2),
        ])
        #expect(misalignedFreq.bucket == .needsRemeasurement)
        #expect(misalignedFreq.verdict == .cannotJudge)
        #expect(misalignedFreq.score == nil)
    }

    @Test("Aligned >=2-angle sample is always evaluable even when signal is flat or noisy")
    func evaluableIncludesWeakAndFlat() throws {
        let flat = try judge([group(flatOne + [loop(3, 0, 2.0), loop(3, 30, 1.98)])])
        #expect(flat.bucket == .evaluable)
        #expect(flat.score != nil)
        #expect((flat.score ?? 100) < 40)

        let noisy = try judge([group(flatOne + [loop(3, 0, 2.0, noise: 0.5), loop(3, 30, 1.0, noise: 0.5)])])
        #expect(noisy.bucket == .evaluable)
        #expect(noisy.score != nil)
    }

    // MARK: Smooth physics bottleneck scoring

    @Test("Smooth scoring avoids SNR=8 cliff and penalizes open loops and varying 1ω")
    func smoothBottleneckBehavior() throws {
        // SNR = 7.76 (just below hard cutoff 8) still outscores a flat sample cleanly
        let nearCutoff = try judge([group(flatOne + [loop(2, 0, 2.0, noise: 2.0 / 7.76), loop(2, 30, 0.4, noise: 0.2)])])
        let flat = try judge([group(flatOne + [loop(3, 0, 2.0), loop(3, 30, 1.98)])])
        let strong = try judge([group(flatOne + [loop(3, 0, 2.0), loop(3, 30, 0.5)])])
        #expect((strong.score ?? 0) > (nearCutoff.score ?? 0))
        #expect((nearCutoff.score ?? 0) > (flat.score ?? 0))

        // Open loop (no HFE) is penalized relative to clean closed loop with same WA
        let open = try judge([group(flatOne + [loop(3, 0, nil, wa: 2.0), loop(3, 30, nil, wa: 0.5)])])
        #expect((open.score ?? 100) < (strong.score ?? 0))

        // Varying 1ω (>10%) lowers controlFlatness and total score sharply
        let varying1w = try judge([group([loop(1, 0, 3.0), loop(1, 30, 1.5), loop(3, 0, 2.0), loop(3, 30, 0.5)])])
        #expect((varying1w.scoreBreakdown?.controlFlatness ?? 1) < (strong.scoreBreakdown?.controlFlatness ?? 0))
        #expect((varying1w.score ?? 100) < (strong.score ?? 0))
    }

    @Test("Excludes ~3x 1ω scale jumps and opposite-sign minority angles consistently")
    func structural1wExclusions() throws {
        let stepped = group([
            loop(1, 0, 1.0), loop(1, 30, 1.0), loop(1, 60, 3.1),
            loop(3, 0, 2.0), loop(3, 30, 0.8), loop(3, 60, 2.0),
        ])
        let steppedRes = try judge([stepped])
        #expect(steppedRes.bucket == .evaluable)
        #expect((steppedRes.score ?? 0) > 70)
        #expect(steppedRes.because.joined().contains("60°"))

        let signed = group([
            loop(1, 0, 3.0), loop(1, 30, 3.0), loop(1, 60, -3.0),
            loop(3, 0, 2.0), loop(3, 30, 0.8), loop(3, 60, -2.0),
        ])
        let signedRes = try judge([signed])
        #expect(signedRes.bucket == .evaluable)
        #expect((signedRes.score ?? 0) > 70)
        #expect(signedRes.because.joined().contains("60°"))
    }

    @Test("Multi-temperature consistency increases sample score monotonically")
    func multiTemperatureBonus() throws {
        let oneT = try judge([group(flatOne + [loop(3, 0, 2.0), loop(3, 30, 0.8)], temperature: 50)])
        let twoT = try judge([
            group(flatOne + [loop(3, 0, 2.0), loop(3, 30, 0.8)], temperature: 50),
            group(flatOne + [loop(3, 0, 2.0), loop(3, 30, 0.8)], temperature: 70),
        ])
        #expect((twoT.score ?? 0) > (oneT.score ?? 0))
    }

    @Test("Existing higheronly keeps score, scoreBreakdown, bucket and strategy nil")
    func backwardCompatibility() throws {
        let res = try judge([group(flatOne + [loop(3, 0, 2.0), loop(3, 30, 1.0)])], where: "higheronly(2w, 3w)")
        #expect(res.verdict == .yes)
        #expect(res.score == nil)
        #expect(res.scoreBreakdown == nil)
        #expect(res.bucket == nil)
        #expect(res.strategy == nil)
    }
}
