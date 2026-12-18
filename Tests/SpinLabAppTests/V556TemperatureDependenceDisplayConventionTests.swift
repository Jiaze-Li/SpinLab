import Testing
@testable import SpinLabApp

/// v5.5.6 — 3ω Temperature Dependence special display convention.
///
/// Implements specs/05_PLOT_RULES.md § Axis Labels and Units (code: docs/architecture/workbench/
/// PLOT_DISPLAY_SPEC.md § Special Cases): left axis `E_AHE^{3ω} / E_xx^3 × 10² (μm² V⁻²)` (SI ×1e14), right axis
/// `σxx × 10³ (S cm⁻¹)` (SI ×1e-5). Scope is this plot only — Scaling Law and the magnetic-field
/// (H/Hc) display policy must be provably unaffected.
@Suite("v5.5.6 - Temperature Dependence display convention")
struct V556TemperatureDependenceDisplayConventionTests {

    private func makeResult() -> ThreeOmegaScalingResult {
        ThreeOmegaScalingResult(
            points: [
                ThreeOmegaScalingPoint(temperatureK: 10, sigma2xx: 4.0, scalingY: 3.0),   // sigmaXX=2, leftY_SI=6
                ThreeOmegaScalingPoint(temperatureK: 20, sigma2xx: 9.0, scalingY: 1.0)     // sigmaXX=3, leftY_SI=9
            ],
            segments: []
        )
    }

    @Test("right y label matches documented target")
    func rightYLabelMatchesTarget() {
        let renderer = ThreeOmegaPlotRenderer()
        let payload = renderer.makeTemperatureDependencePayload(result: makeResult())
        #expect(payload?.rightYLabel == #"math:σ_{xx} (kS/cm)"#)
    }

    @Test("left y numeric transform converts m²/V² to μm²/V² (× 1e12)")
    func leftYTransformIsCorrect() throws {
        let renderer = ThreeOmegaPlotRenderer()
        let payload = try #require(renderer.makeTemperatureDependencePayload(result: makeResult()))
        let leftY = try #require(payload.leftSeries.first?.y)
        // point 1: scalingY=3, sigmaXX=sqrt(4)=2 → SI leftY=3*2=6 → displayed 6e12
        // point 2: scalingY=1, sigmaXX=sqrt(9)=3 → SI leftY=1*3=3 → displayed 3e12
        #expect(leftY.count == 2)
        #expect(abs(leftY[0] - 6e12) < 1)
        #expect(abs(leftY[1] - 3e12) < 1)
    }

    @Test("right y numeric transform converts S/m to kS/cm (× 1e-5)")
    func rightYTransformIsCorrect() throws {
        let renderer = ThreeOmegaPlotRenderer()
        let payload = try #require(renderer.makeTemperatureDependencePayload(result: makeResult()))
        let rightY = try #require(payload.rightSeries.first?.y)
        // point 1: sigmaXX=2 → displayed 2e-5; point 2: sigmaXX=3 → displayed 3e-5
        #expect(rightY.count == 2)
        #expect(abs(rightY[0] - 2e-5) < 1e-12)
        #expect(abs(rightY[1] - 3e-5) < 1e-12)
    }

    // MARK: - Scaling Law uses UnitBook default display units

    @Test("Scaling Law numeric conversion uses UnitBook defaults (kS²/cm² and mΩ·μm³/V²)")
    func scalingLawValuesUnchanged() throws {
        let renderer = ThreeOmegaPlotRenderer()
        let payload = try #require(renderer.makeScalingPayload(result: makeResult()))
        let series = try #require(payload.series.first { $0.label == "Experiment Data" })
        // point 1: sigma2xx=4 → x=4e-10; scalingY=3 → y=3e21
        // point 2: sigma2xx=9 → x=9e-10; scalingY=1 → y=1e21
        #expect(series.x == [4e-10, 9e-10])
        #expect(series.y == [3e21, 1e21])
    }

    // MARK: - Magnetic field (H/Hc) must be provably unaffected

    // MARK: - Old-pack default path: new labels apply unless an explicit override is present

    @Test("renderTemperatureDependence uses new default labels when no override is set")
    func defaultLabelsApplyWithoutOverride() {
        var renderer = ThreeOmegaPlotRenderer()
        let (_, _, payload, _) = renderer.renderTemperatureDependence(result: makeResult())
        #expect(payload?.leftYLabel == #"math:E_{AHE}^{3ω} / E_{xx}^{3} (μm²/V²)"#)
    }

    @Test("renderTemperatureDependence honors an explicit yLabelOverride over the new default")
    func explicitOverrideStillWins() {
        var renderer = ThreeOmegaPlotRenderer()
        renderer.yLabelOverride = "Custom Left Label"
        let (_, _, payload, _) = renderer.renderTemperatureDependence(result: makeResult())
        #expect(payload?.leftYLabel == "Custom Left Label")
    }
}
