import Testing
@testable import SpinLabApp

@Suite("v5.11.9 - RT label migration regression")
struct V5119RTLabelMigrationRegressionTests {

    @Test("RTPlotRenderer manifest payload keeps plain-text labels")
    func rtPlotRendererManifestAxisLabelsAreVocabularyPlainText() {
        let payload = RTPlotRenderer().makePayloads(results: [makeRTResult()])?.manifestPayload
        #expect(payload?.axisMapping.xField == "Temperature (K)")
        #expect(payload?.axisMapping.yField == "Rxx (Ω)")
    }

    private func makeRTResult() -> RTAnalysisResult {
        RTAnalysisResult(
            workflowID: "RT",
            sourceFilePath: "/tmp/rt.lvm",
            sampleKey: "sample-1",
            format: .lvm,
            device: "0deg",
            temperatureK: [10, 20, 30],
            rxx: [100, 101, 102]
        )
    }

    private func makeThreeOmegaRTResult() -> ThreeOmegaRTResult {
        ThreeOmegaRTResult(
            device: "0deg",
            temperatureK: [10, 20, 30],
            rxx: [100, 101, 102]
        )
    }
}
