import Testing
@testable import SpinLabApp

@Suite("v5.11.8 - ThreeOmega label migration regression")
struct V5118ThreeOmegaLabelMigrationRegressionTests {

    @Test("renderer axis-label constants are unchanged after vocabulary migration")
    func rendererAxisLabelsUnchanged() {
        // Field/Hc labels migrated to the magnetic-field-unit policy (v5.5.6); Temperature
        // Dependence's σxx/E-ratio labels migrated to their approved special-case display
        // convention (v5.5.6); everything else remains the current visible label — Phase 2 only
        // rerouted where they are sourced from.
        #expect(WorkbenchPlotDisplayVocabulary.magneticFieldLabel(
            for: .externalMagneticField, context: .plotAxis, unit: .tesla
        ) == "μ₀H (T)")
        #expect(ThreeOmegaPlotRenderer.temperatureAxisLabel == "Temperature (K)")
        #expect(ThreeOmegaPlotRenderer.deviceAngleAxisLabel == "Ψ (deg)")
        #expect(ThreeOmegaPlotRenderer.r1AxisLabel == #"math:R^{1ω} (Ω)"#)
        #expect(ThreeOmegaPlotRenderer.r3AxisLabel == #"math:R^{3ω} (Ω)"#)
        #expect(ThreeOmegaPlotRenderer.rAHE1AxisLabel == #"math:R_{AHE}^{1ω} (Ω)"#)
        #expect(ThreeOmegaPlotRenderer.rAHE3AxisLabel == #"math:R_{AHE}^{3ω} (Ω)"#)
        #expect(ThreeOmegaPlotRenderer.hcAxisLabel == "μ₀Hc (mT)")
        #expect(ThreeOmegaPlotRenderer.rxxAxisLabel == #"math:R_{xx} (Ω)"#)
        #expect(ThreeOmegaPlotRenderer.sigmaXXAxisLabel == #"math:σ_{xx} × 10^{3} (S cm^{-1})"#)
        #expect(ThreeOmegaPlotRenderer.eAHEOverE3AxisLabel == #"math:E_{AHE}^{3ω} / E_{xx}^{3} × 10^{2} (μm^{2} V^{-2})"#)
        #expect(ThreeOmegaPlotRenderer.rAHEAxisLabel == #"math:R_{AHE} (Ω)"#)
        #expect(ThreeOmegaPlotRenderer.scalingXAxisLabel == #"math:σ_{xx}^{2} × 10^{7} (S^{2} cm^{-2})"#)
        #expect(ThreeOmegaPlotRenderer.scalingYAxisLabel == #"math:E_{AHE}^{3ω} / (E_{xx}^{3}·σ_{xx}) × 10^{2} (Ω·μm^{3}·V^{-2})"#)
    }
}
