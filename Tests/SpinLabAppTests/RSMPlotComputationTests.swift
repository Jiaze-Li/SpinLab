import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// #455: the standalone RSM computation gives the same heatmap as the builder and renderer calls the page made before.
@Suite("RSM plot computation")
struct RSMPlotComputationTests {

    /// HL-plane scan: K is fixed, so only the HL view forms a grid.
    private static let hlScan = """
    H        K        L        Detector
    -1.0     0.0      1.0      100.0
     0.0     0.0      1.0      200.0
     1.0     0.0      1.0      150.0
    -1.0     0.0      1.5      110.0
     0.0     0.0      1.5      250.0
     1.0     0.0      1.5      180.0
    -1.0     0.0      2.0       90.0
     0.0     0.0      2.0      300.0
     1.0     0.0      2.0      120.0
    """

    private func measurement() throws -> LoadedMeasurement {
        try RSMTextLoader.parseMeasurement(text: Self.hlScan, sourceFilePath: "/data/PN120/rsm.txt")
    }

    private func display(_ state: HeatmapTabRenderState = .init()) -> RSMPlotComputation.DisplayInput {
        RSMPlotComputation.DisplayInput(displayState: state, workflowID: WorkflowKey.rsm.rawValue)
    }

    @Test("the payload matches the builder call with the page's overrides")
    func payloadParityWithBuilder() throws {
        let dataset = RSMDataParser.interpret(try measurement(), title: "PN120", sourceRef: "/data/PN120/rsm.txt")
        var state = HeatmapTabRenderState()
        state.xLabelOverride = "H custom"
        state.zLabelOverride = "Counts"
        state.colormapKey = "viridis"

        var expected = try RSMHeatmapPayloadBuilder.build(
            from: dataset,
            options: .init(workflowID: WorkflowKey.rsm.rawValue, view: .hl, title: "PN120", zLabel: "Counts")
        )
        expected.xLabel = "H custom"
        expected.colormapKey = "viridis"

        let payload = try RSMPlotComputation.payload(dataset: dataset, view: .hl, title: "PN120", display: display(state))
        #expect(payload == expected)
    }

    @Test("without overrides the builder's labels and colormap are kept")
    func defaultsAreKept() throws {
        let dataset = RSMDataParser.interpret(try measurement(), title: "PN120", sourceRef: "")
        let expected = try RSMHeatmapPayloadBuilder.build(
            from: dataset,
            options: .init(
                workflowID: WorkflowKey.rsm.rawValue, view: .hl, title: "PN120",
                zLabel: RSMPlotComputation.publicationZLabel(for: dataset.detectorColumnName)
            )
        )
        let payload = try RSMPlotComputation.payload(dataset: dataset, view: .hl, title: "PN120", display: display())
        #expect(payload == expected)
        #expect(payload.colormapKey == "rsmTurbo")
    }

    @Test("the drawn image matches the shared heatmap pipeline drawing the same payload")
    func renderParityWithPipeline() throws {
        let dataset = RSMDataParser.interpret(try measurement(), title: "PN120", sourceRef: "")
        let input = display()
        let payload = try RSMPlotComputation.payload(dataset: dataset, view: .hl, title: "PN120", display: input)
        let direct = try HeatmapRenderPipeline.render(.init(
            payload: payload,
            colorScaleMode: input.displayState.colorScaleMode,
            zDomainState: input.displayState.zDomainState,
            chartStyle: WorkbenchChartStyle.from(styleParams: input.globalPlotDefaults),
            showColorbar: input.displayState.showColorbar,
            showTitle: input.displayState.showTitle,
            xTickCount: input.displayState.xTickCount,
            yTickCount: input.displayState.yTickCount,
            interpolationMode: input.displayState.interpolationMode
        ))
        let output = try RSMPlotComputation.renderCandidate(dataset: dataset, view: .hl, title: "PN120", display: input)
        #expect(output.imageData == direct.imageData)
    }

    @Test("a fresh analysis replaces a view the scan does not allow; a restore keeps it")
    func viewAdaptation() throws {
        let adapted = try RSMPlotComputation.run(
            measurement: try measurement(), title: "PN120", sourceRef: "", requestedView: .hk,
            adaptView: true, display: display()
        )
        #expect(adapted.view == .hl)
        #expect(!adapted.imageData.isEmpty)

        let kept = try RSMPlotComputation.run(
            measurement: try measurement(), title: "PN120", sourceRef: "", requestedView: .hl,
            adaptView: false, display: display()
        )
        #expect(kept.view == .hl)
        #expect(kept.imageData == adapted.imageData)

        #expect(throws: RSMHeatmapPayloadBuilderError.self) {
            try RSMPlotComputation.run(
                measurement: try measurement(), title: "PN120", sourceRef: "", requestedView: .hk,
                adaptView: false, display: display()
            )
        }
    }
}
