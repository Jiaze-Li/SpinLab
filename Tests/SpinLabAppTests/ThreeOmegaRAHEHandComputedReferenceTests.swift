import Foundation
import Testing
@testable import SpinLabApp

/// #636: a wrong 3ω R_AHE must fail a test. The expected numbers are hand-computed literals, never
/// produced by the code under test. Definitions: THREE_OMEGA_PHYSICS.md §3 (HFE) and the RAHE table.
///
/// Hand computation: high-field intercepts b⁺ = +6 μV and b⁻ = −2 μV, I_rms = 2 mA.
///   V_AHE = (b⁺ − b⁻) / 2 = (6 − (−2)) / 2 = 4 μV = 4e-6 V
///   R_AHE = V_AHE / I_rms = 4e-6 V / 2e-3 A = 2e-3 Ω = 2 mΩ
/// A 0.5 μV/T ordinary-Hall slope is added to both saturated branches; HFE must be blind to it.
@Suite("ThreeOmega RAHE hand-computed reference")
struct ThreeOmegaRAHEHandComputedReferenceTests {

    private let iRms = 2e-3

    /// Square loop, scan +1 T → −1 T → +1 T in 0.1 T steps, switching at ±0.2 T.
    private func signals(field: [Double]) -> ThreeOmegaFitUseCase.Signals {
        let slope = 0.5e-6                       // V/T
        let descCount = field.firstIndex(of: field.min()!)! + 1
        let v3 = field.enumerated().map { i, h -> Double in
            let isDesc = i < descCount
            let up = isDesc ? (h > -0.2) : (h > 0.2)
            return (up ? 6e-6 : -2e-6) + slope * h
        }
        return .init(
            temperatureK: 100, device: "D1", field: field,
            v1: field.map { _ in 0 }, vN: v3, rHall: field.map { _ in 0 }, iRms: iRms
        )
    }

    private var fullField: [Double] {
        let desc = (0...20).map { 1.0 - 0.1 * Double($0) }
        let asc = (1...20).map { -1.0 + 0.1 * Double($0) }
        return (desc + asc).map { ($0 * 1e9).rounded() / 1e9 }
    }

    private func sweep(_ s: ThreeOmegaFitUseCase.Signals) -> ThreeOmegaFieldSweepResult {
        ThreeOmegaFitUseCase().process(signals: s)
    }

    private func rahe3Series(_ payload: WorkbenchPlotPayload?) -> WorkbenchPlotSeries? {
        payload?.series.first { $0.metadata["harmonic"] == "3ω" }
    }

    @Test("V_AHE = 4 μV and R_AHE = 2 mΩ through the fit entry and the R_AHE–T plot data")
    func handComputedValues() throws {
        let result = sweep(signals(field: fullField))

        let fit = try #require(result.v3omegaFit)
        #expect(abs(fit - 4e-6) < 1e-12)                       // V_AHE, V
        let r = try #require(result.rahe(harmonic: 3, method: .highField))
        #expect(abs(r - 2e-3) < 1e-9)                          // R_AHE, Ω

        // What the Workbench shows and saves: the R_AHE–T plot data, in Ω (default) and in mΩ.
        let data = ThreeOmegaIngestionResult(fieldSweeps: [result], device: "D1")
        let methods = ThreeOmegaPlotComputation.Methods(rahe3omega: .highField)
        let shownOhm = try #require(rahe3Series(ThreeOmegaPlotComputation.manifestPayload(.rahe, ingestion: data, methods: methods)))
        #expect(shownOhm.y.count == 1)
        #expect(abs(shownOhm.y[0] - 2e-3) < 1e-9)

        var renderer = ThreeOmegaPlotRenderer()
        renderer.displayUnits[.raheCombined] = "mΩ"
        let shownMilli = try #require(rahe3Series(
            ThreeOmegaPlotComputation.manifestPayload(.rahe, ingestion: data, methods: methods, renderer: renderer)
        ))
        #expect(abs(shownMilli.y[0] - 2.0) < 1e-6)
    }

    @Test("too few high-field points: no fit, nothing drawn from window values")
    func tooFewHighFieldPoints() {
        // 0.5 T steps: only the ±1 T endpoint of each sweep is above 0.7·Hmax → 2 points per side.
        let field = [1.0, 0.5, 0, -0.5, -1.0, -0.5, 0, 0.5, 1.0]
        let result = sweep(signals(field: field))
        #expect(result.v3omegaFit == nil)
        #expect(result.rahe(harmonic: 3, method: .highField) == nil)
        #expect(result.v3omegaWindow.isFinite)                 // WA exists but must not stand in

        let data = ThreeOmegaIngestionResult(fieldSweeps: [result], device: "D1")
        let payload = ThreeOmegaPlotComputation.manifestPayload(
            .rahe, ingestion: data, methods: .init(rahe3omega: .highField)
        )
        #expect(rahe3Series(payload) == nil)
    }
}
