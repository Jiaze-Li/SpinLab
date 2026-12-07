import Foundation
import Testing
@testable import SpinLabApp

/// Hc (loop half-width) extraction through the real `ThreeOmegaFitUseCase.process`.
/// Hc = |H_asc − H_desc| / 2 with crossings located on real ascending/descending scan
/// segments; nil (never 0) when either crossing is missing.
@Suite("V4.1.3 ThreeOmega Hc extraction")
struct V413ThreeOmegaHcExtractionTests {

    private let iRms = 1e-4
    private let hMax = 10_000.0   // Oe
    private let nHalf = 200       // 100 Oe grid step = 0.01 T
    private let gridTolT = 0.006  // half a grid step (+ margin) for midpoint interpolation

    /// Square-loop fixture with independent ascending / descending switching fields (Oe).
    /// `startPositive`: +Hmax → −Hmax → +Hmax, else −Hmax → +Hmax → −Hmax.
    /// 1ω switches at (asc1, desc1); 3ω at (asc3, desc3). No branch bias on col5.
    private func makeLoop(
        startPositive: Bool = true,
        asc1: Double = 5000, desc1: Double = -5000,
        asc3: Double = 3000, desc3: Double = -3000,
        halfLoopOnly: Bool = false
    ) -> ThreeOmegaLVMFile {
        let step = 2.0 * hMax / Double(nHalf)
        let down = (0...nHalf).map { hMax - step * Double($0) }          // +Hmax → −Hmax
        let up = (0...nHalf).map { -hMax + step * Double($0) }           // −Hmax → +Hmax
        let first = startPositive ? down : up
        let second = Array((startPositive ? up : down).dropFirst())
        let H = halfLoopOnly ? first : first + second
        let firstIsDescending = startPositive

        func square(_ h: Double, _ amp: Double, _ hAsc: Double, _ hDesc: Double, descending: Bool) -> Double {
            descending ? (h > hDesc ? amp : -amp) : (h > hAsc ? amp : -amp)
        }
        var col1 = [Double](), col5 = [Double](), col9 = [Double]()
        for (i, h) in H.enumerated() {
            let desc = (i < first.count) ? firstIsDescending : !firstIsDescending
            let r1 = square(h, 0.5, asc1, desc1, descending: desc)
            let r3 = square(h, 0.1, asc3, desc3, descending: desc)
            col1.append(r1 * iRms); col5.append(r3 * iRms); col9.append(r1)
        }
        return ThreeOmegaLVMFile(
            iRms: iRms, iAmpFromFilename: iRms * sqrt(2), temperatureK: 200, device: "0deg",
            fileKind: .fieldSweep, stem: "hc_test", col0: H, col1: col1, col5: col5, col9: col9
        )
    }

    private func oeToT(_ oe: Double) -> Double { oe * 1e-4 }

    @Test("symmetric loop: Hc1 = 0.5 T and Hc3 = 0.3 T (no fabricated cross-branch crossing)")
    func symmetricLoopPositiveStart() throws {
        let r = ThreeOmegaFitUseCase().process(file: makeLoop())
        let hc1 = try #require(r.hc1omega), hc3 = try #require(r.hc3omega)
        #expect(abs(hc1 - 0.5) < gridTolT, "hc1 \(hc1) T; old code returned ≈0.2525 T")
        #expect(abs(hc3 - 0.3) < gridTolT, "hc3 \(hc3) T; old code returned ≈0.152 T")
    }

    @Test("symmetric loop with negative start polarity gives the same Hc")
    func symmetricLoopNegativeStart() throws {
        let r = ThreeOmegaFitUseCase().process(file: makeLoop(startPositive: false))
        let hc1 = try #require(r.hc1omega), hc3 = try #require(r.hc3omega)
        #expect(abs(hc1 - 0.5) < gridTolT)
        #expect(abs(hc3 - 0.3) < gridTolT)
    }

    @Test("unequal |Hc+| and |Hc−| (opposite sign): Hc is the half-width")
    func unequalOppositeSign() throws {
        // asc = +6000, desc = −2000 → half-width 4000 Oe = 0.4 T
        let r = ThreeOmegaFitUseCase().process(file: makeLoop(asc1: 6000, desc1: -2000))
        let hc1 = try #require(r.hc1omega)
        #expect(abs(hc1 - oeToT(4000)) < gridTolT)
    }

    @Test("same-sign crossings (exchange-biased loop): Hc = |Hasc − Hdesc| / 2")
    func sameSignOffsetLoop() throws {
        // asc = +5000, desc = +1000 → half-width 2000 Oe = 0.2 T (old mean-of-|H| gave 0.3 T)
        for startPositive in [true, false] {
            let r = ThreeOmegaFitUseCase().process(
                file: makeLoop(startPositive: startPositive, asc1: 5000, desc1: 1000, asc3: -1000, desc3: -5000)
            )
            let hc1 = try #require(r.hc1omega), hc3 = try #require(r.hc3omega)
            #expect(abs(hc1 - 0.2) < gridTolT, "hc1 \(hc1) (startPositive=\(startPositive))")
            #expect(abs(hc3 - 0.2) < gridTolT, "hc3 \(hc3) (startPositive=\(startPositive))")
        }
    }

    @Test("one-sided scan has no ascending crossing: Hc is nil, not 0 and not a single-side value")
    func missingCrossingIsNil() {
        let r = ThreeOmegaFitUseCase().process(file: makeLoop(halfLoopOnly: true))
        #expect(r.hc1omega == nil)
        #expect(r.hc3omega == nil)
    }

    @Test("signal that never crosses its midpoint on one direction returns nil")
    func noSwitchingOnOneBranch() {
        // Descending branch switches at −5000 Oe, ascending branch never switches (asc beyond range).
        let r = ThreeOmegaFitUseCase().process(file: makeLoop(asc1: 50_000, desc1: -5000))
        #expect(r.hc1omega == nil)
    }

    private func appendCycle(_ a: ThreeOmegaLVMFile, _ b: ThreeOmegaLVMFile) -> ThreeOmegaLVMFile {
        var f = a
        f.col0 += b.col0.dropFirst(); f.col1 += b.col1.dropFirst()
        f.col5 += b.col5.dropFirst(); f.col9 += b.col9.dropFirst()
        return f
    }

    @Test("two cycles switching at different fields are ambiguous: nil")
    func multiCycleDifferentFieldsIsAmbiguous() {
        let file = appendCycle(makeLoop(), makeLoop(asc1: 2000, desc1: -2000, asc3: 1000, desc3: -1000))
        let r = ThreeOmegaFitUseCase().process(file: file)
        #expect(r.hc1omega == nil)
        #expect(r.hc3omega == nil)
    }

    @Test("repeated identical cycles agree and give the same Hc")
    func repeatedIdenticalCycles() throws {
        let file = appendCycle(makeLoop(), makeLoop())
        let r = ThreeOmegaFitUseCase().process(file: file)
        #expect(abs(try #require(r.hc1omega) - 0.5) < gridTolT)
    }

    @Test("noise wiggling across the midpoint inside one transition still gives the true Hc")
    func wiggleWithinOneTransition() throws {
        var file = makeLoop()
        // Flip two consecutive samples right after the ascending switch back below the midpoint.
        let amp = 0.5 * iRms
        if let i = file.col0.indices.last(where: { file.col0[$0] > 5000 && file.col0[$0] < 5400 && file.col1[$0] > 0 }) {
            file.col1[i] = -amp
            file.col1[i + 1] = amp
        }
        let r = ThreeOmegaFitUseCase().process(file: file)
        let hc1 = try #require(r.hc1omega)
        #expect(abs(hc1 - 0.5) < 0.02, "hc1 \(hc1)")
    }

    @Test("process → Hc-vs-T payload shows the half-width in mT for sub-tesla Hc")
    func processedHcDisplaysInMillitesla() throws {
        // asc = +1500, desc = −500 Oe → Hc = 1000 Oe = 0.1 T = 100 mT
        let r = ThreeOmegaFitUseCase().process(file: makeLoop(asc1: 1500, desc1: -500))
        let payload = try #require(ThreeOmegaPlotRenderer().makeHcPayload(sweeps: [r], device: "0deg"))
        let series = try #require(payload.series.first { $0.label == ThreeOmegaPlotRenderer.hc1LegendLabel })
        #expect(payload.axisMapping.yField == "μ₀Hc (mT)")
        #expect(abs(try #require(series.y.first) - 100) < 6)
    }

    @Test("flat/duplicate field samples at the switching point preserve the crossing")
    func flatFieldSampleAtCrossing() throws {
        var file = makeLoop()
        // Duplicate a field value right at the ascending switch (5000 Oe) and force the crossing
        // across that zero-dH pair.
        if let idx = file.col0.lastIndex(where: { $0 == 5000 }) {
            file.col0.insert(5000, at: idx + 1)
            file.col1.insert(0.5 * iRms, at: idx + 1)
            file.col1[idx] = -0.5 * iRms
            file.col5.insert(file.col5[idx], at: idx + 1)
            file.col9.insert(file.col9[idx], at: idx + 1)
        }
        let r = ThreeOmegaFitUseCase().process(file: file)
        let hc1 = try #require(r.hc1omega)
        #expect(abs(hc1 - 0.5) < gridTolT)
    }

    @Test("legacy pre-v6.22.1 pack without hcExtractionVersion recomputes Hc on restore")
    func legacyPackRecomputesHcOnRestore() throws {
        let fresh = ThreeOmegaFitUseCase().process(file: makeLoop())
        var staleSweep = fresh
        staleSweep.hc1omega = 0.2525
        staleSweep.hc3omega = 0.152
        let legacy = ThreeOmegaIngestionResult(
            fieldSweeps: [staleSweep],
            device: "0deg",
            magneticFieldStorageUnit: ThreeOmegaIngestionResult.teslaStorageUnit,
            hcExtractionVersion: ThreeOmegaIngestionResult.legacyHcExtractionVersion
        )
        let upgraded = legacy.normalizedToInternalTesla()
        #expect(upgraded.hcExtractionVersion == ThreeOmegaIngestionResult.currentHcExtractionVersion)
        let hc1 = try #require(upgraded.fieldSweeps.first?.hc1omega)
        let hc3 = try #require(upgraded.fieldSweeps.first?.hc3omega)
        #expect(abs(hc1 - 0.5) < gridTolT)
        #expect(abs(hc3 - 0.3) < gridTolT)
    }

    // MARK: - RAHE3 (HFE) zero-bias ground truth

    @Test("RAHE3 HFE recovers the 0.1 Ω input exactly when the fixture has no branch bias")
    func rahe3HFEZeroBiasGroundTruth() throws {
        // Diagnostic (this PR): with v3w branch bias = 0 the estimator returns 0.1 Ω to ~1e-12;
        // the ~0.0895 Ω seen in V413 comes from the fixture's ±2 µV branch bias combined with
        // coarse sampling (nHalf = 50) and shrinks to 0.0974 / 0.0995 at nHalf = 200 / 1000.
        let r = ThreeOmegaFitUseCase().process(file: makeLoop())
        let rahe3 = try #require(r.rahe(harmonic: 3, method: .highField))
        #expect(abs(rahe3 - 0.1) < 1e-6, "rahe3 \(rahe3)")
    }
}
