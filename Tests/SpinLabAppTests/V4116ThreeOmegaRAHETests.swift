import Foundation
import Testing
@testable import SpinLabApp

@Suite("V4116 ThreeOmegaFieldSweepResult.rahe(harmonic:method:)")
struct V4116ThreeOmegaRAHETests {

    private func makeSweep(
        iRms: Double = 1e-4,
        rahe1: Double? = 0.5,
        rahe1WA: Double? = 0.48,
        v3window: Double = 2e-5,
        v3fit: Double? = 1.8e-5
    ) -> ThreeOmegaFieldSweepResult {
        ThreeOmegaFieldSweepResult(
            temperatureK: 200,
            device: "0deg",
            hField: [-100, 0, 100],
            r1omega: [-1, 0, 1],
            r3omega: [0, 0, 0],
            iRms: iRms,
            rahe1omega: rahe1,
            rahe1omegaWA: rahe1WA,
            hc1omega: nil, hc3omega: nil,
            v3omegaWindow: v3window,
            v3omegaFit: v3fit
        )
    }

    // MARK: - 1ω

    @Test("rahe(1, .highField) returns rahe1omega")
    func rahe1HFE() {
        let s = makeSweep(rahe1: 0.5)
        #expect(s.rahe(harmonic: 1, method: .highField) == 0.5)
    }

    @Test("rahe(1, .window) returns rahe1omegaWA")
    func rahe1WA() {
        let s = makeSweep(rahe1WA: 0.48)
        #expect(s.rahe(harmonic: 1, method: .window) == 0.48)
    }

    // MARK: - 3ω normal

    @Test("rahe(3, .highField) uses v3omegaFit / iRms when fit exists")
    func rahe3HFENormal() {
        let s = makeSweep(iRms: 1e-4, v3window: 2e-5, v3fit: 1.8e-5)
        let expected = 1.8e-5 / 1e-4
        #expect(s.rahe(harmonic: 3, method: .highField) == expected)
    }

    @Test("rahe(3, .window) uses v3omegaWindow / iRms")
    func rahe3WA() {
        let s = makeSweep(iRms: 1e-4, v3window: 2e-5)
        let expected = 2e-5 / 1e-4
        #expect(s.rahe(harmonic: 3, method: .window) == expected)
    }

    // MARK: - 3ω HFE failure: no window fallback

    @Test("rahe(3, .highField) returns nil when v3omegaFit is nil, even with a window value")
    func rahe3HFEFailedNoFallback() {
        let s = makeSweep(iRms: 1e-4, v3window: 2e-5, v3fit: nil)
        #expect(s.rahe(harmonic: 3, method: .highField) == nil)
        #expect(s.rahe(harmonic: 3, method: .window) == 2e-5 / 1e-4)
    }

    // MARK: - R_AHE–T notes for what is not drawn

    private func fitted(_ temperatureK: Double, hallCloses: Bool) -> ThreeOmegaFieldSweepResult {
        // hallCloses == false: the 1ω loop only switches at the largest field, so it is still open there and has no HFE.
        let good = ThreeOmegaLoopExtractionTests.signals(points: 60)
        var signals = good
        signals.temperatureK = temperatureK
        if !hallCloses {
            signals.rHall = ThreeOmegaLoopExtractionTests.loop(points: 60, hMax: 3, hc: 2.9, amp: 3.5, slope: 0, offset: 0, seed: 1).values
        }
        return ThreeOmegaFitUseCase().process(signals: signals)
    }

    private func notes(_ sweeps: [ThreeOmegaFieldSweepResult], _ method: ThreeOmegaV3Method = .highField) -> [String] {
        ThreeOmegaPlotComputation.raheNotes(
            ingestion: ThreeOmegaIngestionResult(fieldSweeps: sweeps, rtResult: nil, device: "0deg"),
            methods: .init(rahe1omega: method, rahe3omega: method)
        )
    }

    @Test("A temperature without 1ω HFE is left off the curve and named with the extraction's reason")
    func missingFirstHarmonicPoint() throws {
        let sweeps = [fitted(50, hallCloses: true), fitted(30, hallCloses: false), fitted(100, hallCloses: true)]
        #expect(sweeps[1].rahe1omega == nil && sweeps[1].rahe1omegaWA != nil)

        let payload = try #require(ThreeOmegaPlotRenderer().makeRAHEPayload(
            sweeps: sweeps, device: "0deg", seriesOrder: nil, rahe1Method: .highField, rahe3Method: .highField
        ))
        #expect(payload.series.map(\.x.count) == [2, 3])

        let lines = notes(sweeps)
        #expect(lines.count == 1)
        #expect(lines.first?.hasPrefix("30 K: High-field extrapolation gives no R_AHE(1ω) (the loop is still open near the largest field") == true)
        #expect(notes(sweeps, .window).isEmpty)
    }

    @Test("A 1ω curve with no value at any temperature is explained in one line, not silently absent")
    func missingFirstHarmonicCurve() throws {
        let sweeps = [30.0, 50, 100].map { fitted($0, hallCloses: false) }
        let payload = try #require(ThreeOmegaPlotRenderer().makeRAHEPayload(
            sweeps: sweeps, device: "0deg", seriesOrder: nil, rahe1Method: .highField, rahe3Method: .highField
        ))
        #expect(payload.series.count == 1)
        let lines = notes(sweeps)
        #expect(lines.count == 1 && lines.first?.hasPrefix("30 K, 50 K, 100 K: High-field extrapolation gives no R_AHE(1ω) (") == true)
    }

    @Test("The analysed harmonic gets the same note; a result saved without reasons says the reason is not recorded")
    func missingThirdHarmonicWithoutRecordedReason() throws {
        let saved = try JSONDecoder().decode(
            ThreeOmegaFieldSweepResult.self, from: JSONEncoder().encode(makeSweep(v3fit: nil))
        )
        #expect(saved.raheAbsence == nil)
        let lines = notes([saved])
        #expect(lines.count == 1)
        #expect(lines.first?.hasPrefix("200 K: High-field extrapolation gives no R_AHE(3ω) (this saved result does not record the reason") == true)
    }

    // MARK: - Edge cases

    @Test("rahe(3, .highField) returns nil when iRms ≈ 0")
    func rahe3ZeroIRms() {
        let s = makeSweep(iRms: 0)
        #expect(s.rahe(harmonic: 3, method: .highField) == nil)
    }

    @Test("rahe(3, .window) returns nil when v3omegaWindow is NaN")
    func rahe3WANaN() {
        let s = makeSweep(v3window: .nan)
        #expect(s.rahe(harmonic: 3, method: .window) == nil)
    }

    @Test("rahe returns nil for invalid harmonic")
    func raheInvalidHarmonic() {
        let s = makeSweep()
        #expect(s.rahe(harmonic: 2, method: .highField) == nil)
    }
}
