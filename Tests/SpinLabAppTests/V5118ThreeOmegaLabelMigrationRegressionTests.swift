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
        #expect(ThreeOmegaPlotRenderer.hcAxisLabel == "μ₀Hc (mT)")
        #expect(V.plotLabel(for: .temperature) == V.label(for: .temperature, context: .plotAxis))
        #expect(V.plotLabel(for: .deviceAngle) == V.label(for: .deviceAngle, context: .plotAxis))
        #expect(V.plotLabel(for: .resistance1omega) == V.label(for: .resistance1omega, context: .plotAxis))
        #expect(V.plotLabel(for: .resistance3omega) == V.label(for: .resistance3omega, context: .plotAxis))
        #expect(V.plotLabel(for: .rahe1omega) == V.label(for: .rahe1omega, context: .plotAxis))
        #expect(V.plotLabel(for: .rahe3omega) == V.label(for: .rahe3omega, context: .plotAxis))
        #expect(V.plotLabel(for: .rxx) == V.label(for: .rxx, context: .plotAxis))
        #expect(V.plotLabel(for: .raheCombined) == V.label(for: .raheCombined, context: .plotAxis))
    }
}
