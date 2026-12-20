import Testing
import Foundation
@testable import SpinLabApp

@Suite("V5.1.14 AHE Metric Source")
struct V5114AHEMetricSourceTests {

    // INV-4: metric extraction reads sampleID (typed metadata), NOT label
    @Test("INV-4: metric key comes from sampleID, not label")
    func metricKeyFromSampleID() throws {
        let series = WorkbenchPlotSeries(
            label: "LabelX | channel | file",
            x: [-1.0, 0.0, 1.0],
            y: [-0.5, 0.0, 0.5],
            sampleID: "MetaY"
        )
        let result = ExtractAHEMetricsUseCase.extractPartialMetricsPerSeries(from: [series])
        #expect(result.failedLabels.isEmpty)
        #expect(result.metrics["MetaY"] != nil, "metric must be keyed by sampleID 'MetaY'")
        #expect(result.metrics["LabelX"] == nil, "metric must NOT be keyed by parsed label 'LabelX'")
    }

    // INV-4b: series without sampleID produces extraction failure
    @Test("INV-4b: series without sampleID produces unparseable label failure")
    func missingsSampleIDFails() {
        let series = WorkbenchPlotSeries(
            label: "SomeLabel",
            x: [1.0],
            y: [1.0]
            // sampleID not set → nil
        )
        let result = ExtractAHEMetricsUseCase.extractPartialMetricsPerSeries(from: [series])
        #expect(result.metrics.isEmpty)
        #expect(result.failedLabels.contains("SomeLabel"))
    }
}
