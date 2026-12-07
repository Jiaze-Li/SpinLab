import Foundation
import Testing
@testable import SpinLabApp

@Suite("ThreeOmega scaling-law math labels")
struct ThreeOmegaScalingMathLabelTests {

    private let expectedScalingXLabel = "σ_{xx}^{2} × 10^{7} (S^{2} cm^{-2})"
    private let expectedScalingYLabel = "E_{AHE}^{3ω} / (E_{xx}^{3}·σ_{xx}) × 10^{2} (Ω·μm^{3}·V^{-2})"

    @MainActor
    @Test("Scaling-law payload carries the math axis labels and renders")
    func renderScalingProducesOutput() {
        let result = ThreeOmegaScalingResult(
            points: [
                ThreeOmegaScalingPoint(
                    temperatureK: 300,
                    sigma2xx: 1.25e12,
                    scalingY: 3.5e-4
                )
            ],
            segments: []
        )

        let renderer = ThreeOmegaPlotRenderer()
        let payload = renderer.makeScalingPayload(result: result)
        #expect(payload?.axisMapping.xField.contains(expectedScalingXLabel) == true)
        #expect(payload?.axisMapping.yField.contains(expectedScalingYLabel) == true)
        let (data, _, layout, _, warnings) = ThreeOmegaSharedRenderRoute.render(payload: payload, tab: .scaling)
        #expect(data != nil)
        #expect(layout != nil)
        #expect(warnings.isEmpty)
    }
}
