import Testing
@testable import SpinLabApp

@Suite("v5.11.8 - ThreeOmega label migration regression")
struct V5118ThreeOmegaLabelMigrationRegressionTests {

    @Test("renderer axis-label constants are unchanged after vocabulary migration")
    func rendererAxisLabelsUnchanged() {
        typealias V = WorkbenchPlotDisplayVocabulary
        // Field/Hc labels migrated to the magnetic-field-unit policy (v5.5.6); Temperature
        // Dependence's σxx/E-ratio labels migrated to their approved special-case display
        // convention (v5.5.6); everything else remains the current visible label — Phase 2 only
        // rerouted where they are sourced from.
        #expect(WorkbenchPlotDisplayVocabulary.magneticFieldLabel(
            for: .externalMagneticField, context: .plotAxis, unit: .tesla
        ) == "μ₀H (T)")
        #expect(ThreeOmegaPlotRenderer.temperatureAxisLabel == V.label(for: .temperature, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.deviceAngleAxisLabel == V.label(for: .deviceAngle, context: .plotAxis))
        // Remaining renderer constants must stay wired to the vocabulary (literals are pinned in V5117).
        #expect(ThreeOmegaPlotRenderer.r1AxisLabel == V.label(for: .resistance1omega, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.r3AxisLabel == V.label(for: .resistance3omega, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.rAHE1AxisLabel == V.label(for: .rahe1omega, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.rAHE3AxisLabel == V.label(for: .rahe3omega, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.hcAxisLabel == "μ₀Hc (mT)")
        #expect(ThreeOmegaPlotRenderer.rxxAxisLabel == V.label(for: .rxx, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.sigmaXXAxisLabel == V.label(for: .sigmaXX, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.eAHEOverE3AxisLabel == V.label(for: .temperatureDependenceERatio, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.rAHEAxisLabel == V.label(for: .raheCombined, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.scalingXAxisLabel == V.label(for: .scalingLawX, context: .plotAxis))
        #expect(ThreeOmegaPlotRenderer.scalingYAxisLabel == V.label(for: .scalingLawY, context: .plotAxis))
    }
}
