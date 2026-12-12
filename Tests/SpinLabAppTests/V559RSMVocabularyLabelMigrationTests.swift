import Testing
@testable import SpinLabApp

@Suite("v5.5.9 - RSM labels route through WorkbenchPlotDisplayVocabulary")
struct V559RSMVocabularyLabelMigrationTests {

    @Test("RSMView H/K/L axis labels match the vocabulary output")
    func rsmViewAxisLabelsMatchVocabulary() {
        let expectedH = WorkbenchPlotDisplayVocabulary.label(for: .reciprocalH, context: .plotAxis)
        let expectedK = WorkbenchPlotDisplayVocabulary.label(for: .reciprocalK, context: .plotAxis)
        let expectedL = WorkbenchPlotDisplayVocabulary.label(for: .reciprocalL, context: .plotAxis)

        #expect(RSMView.hl.xLabel == expectedH)
        #expect(RSMView.hl.yLabel == expectedL)
        #expect(RSMView.kl.xLabel == expectedK)
        #expect(RSMView.kl.yLabel == expectedL)
        #expect(RSMView.hk.xLabel == expectedH)
        #expect(RSMView.hk.yLabel == expectedK)
    }

    @Test("RSM default intensity label matches the vocabulary output")
    func rsmDefaultIntensityLabelMatchesVocabulary() {
        let expected = WorkbenchPlotDisplayVocabulary.label(for: .diffractionIntensity, context: .plotAxis)

        #expect(RSMPlotComputation.publicationZLabel(for: "Detector") == expected)
        #expect(RSMPlotComputation.publicationZLabel(for: "detector") == expected)
        #expect(RSMPlotComputation.publicationZLabel(for: "") == expected)
    }

    @Test("Non-standard raw column names still pass through unchanged (not forced into vocabulary)")
    func rsmCustomColumnNamesStillPassThrough() {
        #expect(RSMPlotComputation.publicationZLabel(for: "Intensity") == "Intensity")
        #expect(RSMPlotComputation.publicationZLabel(for: "κ (W/m·K)") == "κ (W/m·K)")
    }

}
