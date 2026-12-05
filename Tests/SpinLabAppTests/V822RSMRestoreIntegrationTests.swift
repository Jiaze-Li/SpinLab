import Foundation
import Testing
@testable import SpinLabApp

// MARK: - Restore envelope helper

private struct RSMRestoreEnvelope: Codable, Hashable, Sendable {
    var packState: RSMPackState
    var displayState: HeatmapTabRenderState
}

private func makeEnvelope(
    sourceIdentity: String,
    detectorColumnName: String,
    activeView: RSMView = .hl,
    displayState: HeatmapTabRenderState = .init()
) -> RSMRestoreEnvelope {
    RSMRestoreEnvelope(
        packState: RSMPackState(
            sourceFileIdentity: sourceIdentity,
            detectorColumnName: detectorColumnName,
            activeView: activeView
        ),
        displayState: displayState
    )
}

// MARK: - RSM restore integration tests

@Suite("RSM restore integration")
struct V822RSMRestoreIntegrationTests {

    @Test("Encoded restore does not require rendered PNG")
    func encodedRestoreDoesNotRequireRenderedPNG() throws {
        let envelope = makeEnvelope(
            sourceIdentity: "/tmp/rsm-restore-codable.dat",
            detectorColumnName: "Detector",
            activeView: .hl
        )

        let data = try JSONEncoder().encode(envelope)
        let json = String(decoding: data, as: UTF8.self)

        #expect(!json.contains("imageData"))
        #expect(!json.contains("renderedPNG"))
        #expect(!json.contains("png"))
    }

    @Test("Encoded restore does not require HeatmapPlotLayout")
    func encodedRestoreDoesNotRequireHeatmapPlotLayout() throws {
        let envelope = makeEnvelope(
            sourceIdentity: "/tmp/rsm-restore-no-heatmap.dat",
            detectorColumnName: "Detector",
            activeView: .hl,
            displayState: HeatmapTabRenderState(
                titleOverride: "Layout-free restore",
                colorScaleMode: .linear
            )
        )

        let data = try JSONEncoder().encode(envelope)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Issue.record("Encoded restore envelope should be a JSON object.")
            return
        }
        let keys = Set(object.keys)

        #expect(!keys.contains("layout"))
        #expect(!keys.contains("HeatmapPlotLayout"))
        #expect(!keys.contains("activeLayout"))
    }

    @Test("Cartesian XY render path remains untouched")
    func cartesianXYRenderPathRemainsUntouched() throws {
        let payload = WorkbenchPlotPayload(
            workflowID: "xy",
            workflowDisplayName: "XY Rotation",
            title: "XY Restore Smoke",
            axisMapping: WorkbenchAxisMapping(xField: "X", yField: "Y"),
            series: [
                WorkbenchPlotSeries(
                    label: "Series 1",
                    x: [0.0, 1.0, 2.0],
                    y: [1.0, 2.0, 3.0]
                )
            ]
        )

        let output = try WorkbenchRenderPipeline.render(.init(payload: payload))

        #expect(!output.imageData.isEmpty)
        #expect(output.layout.chartTitle == "XY Restore Smoke")
        #expect(output.layout.xAxisLabel == "X")
        #expect(output.layout.yAxisLabel == "Y")
    }
}
