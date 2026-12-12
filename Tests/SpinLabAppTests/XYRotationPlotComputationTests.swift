import Testing
import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

/// The XY rotation computation gives the same plot data as the renderer path the Workbench used before (#455).
@Suite("XY rotation plot computation")
struct XYRotationPlotComputationTests {

    private func sweep(_ temperature: Double, stem: String, rxy: Bool = true) -> XYRotationAngleSweep {
        XYRotationAngleSweep(
            temperatureK: temperature,
            stem: stem,
            sourceKind: .dat,
            angleDeg: [0, 90, 180, 270, 360],
            resistanceXX: [100, 102 + temperature / 100, 100, 98, 100],
            resistanceXY: rxy ? [0, 1, 0, -1, 0] : nil,
            defaultPhiOffset: 0,
            measurementFilePath: "/data/\(stem).dat"
        )
    }

    private var ingestion: XYRotationIngestionResult {
        XYRotationIngestionResult(
            sweeps: [sweep(10, stem: "a"), sweep(80, stem: "b", rxy: false), sweep(300, stem: "c")],
            device: "D1"
        )
    }

    private var settings: XYRotationPlotComputation.Settings {
        XYRotationPlotComputation.Settings(
            minGapFraction: 0.2, centerBaseline: true, linearDetrend: false,
            phiOffsetOverrides: [:], titleTemplate: "#tab #device", titleTokens: ["sample": "S1"]
        )
    }

    private var renderer: XYRotationPlotRenderer {
        var renderer = XYRotationPlotRenderer()
        renderer.workflowID = settings.workflowID
        renderer.minGapFraction = settings.minGapFraction
        renderer.centerBaseline = settings.centerBaseline
        renderer.linearDetrend = settings.linearDetrend
        renderer.titleTemplate = settings.titleTemplate
        renderer.titleTokens = settings.titleTokens
        renderer.phiOffsetOverrides = settings.phiOffsetOverrides
        return renderer
    }

    @Test("Rxx redraw data matches the renderer")
    func rxxMatchesRenderer() throws {
        let input = ingestion
        let order = input.sweeps.reversed().map(\.id)
        let hidden = [input.sweeps[1].id]
        let data = try #require(XYRotationPlotComputation.plotData(
            .rxxVsPhi, ingestion: input, settings: settings, seriesOrder: order, hiddenSeriesKeys: hidden
        ))
        let manifest = renderer.makeRxxVsPhiPayload(sweeps: input.sweeps, device: input.device, seriesOrder: order)
        let display = try #require(renderer.makeRxxVsPhiDisplayPayload(
            sweeps: input.sweeps, device: input.device, seriesOrder: order, hiddenSeriesKeys: hidden
        ))
        #expect(data.manifestPayload == manifest)
        #expect(data.displayPayload == display.payload)
        #expect(data.warnings == display.warnings)
        let options = XYRotationPlotRenderer.stackedOptions(sweepCount: 3)
        #expect(data.baseOptions.height == options.height)
        #expect(data.baseOptions.fixedXMin == 0)
        #expect(data.baseOptions.fixedXMax == 360)
    }

    @Test("Rxy data uses only sweeps with Rxy")
    func rxyMatchesRenderer() throws {
        let input = ingestion
        let data = try #require(XYRotationPlotComputation.plotData(.rxyVsPhi, ingestion: input, settings: settings))
        let manifest = renderer.makeRxyVsPhiPayload(sweeps: input.sweeps, device: input.device)
        let display = try #require(renderer.makeRxyVsPhiDisplayPayload(sweeps: input.sweeps, device: input.device))
        #expect(data.manifestPayload == manifest)
        #expect(data.displayPayload == display.payload)
        #expect(data.baseOptions.height == XYRotationPlotRenderer.stackedOptions(sweepCount: 2).height)
    }

    @Test("Fresh Rxx data puts the curves in the carried order first")
    func freshRxxAppliesOrder() throws {
        let input = ingestion
        let order = [input.sweeps[2].id, input.sweeps[0].id]
        let data = try #require(XYRotationPlotComputation.freshPlotData(
            .rxxVsPhi, ingestion: input, settings: settings, seriesOrder: order
        ))
        let ordered = AlignXYSeriesOrderUseCase.applySeriesOrder(order, to: input.sweeps)
        #expect(data.manifestPayload == renderer.makeRxxVsPhiPayload(sweeps: ordered, device: input.device))
        let fresh = try #require(XYRotationPlotComputation.freshPlotData(.rxyVsPhi, ingestion: input, settings: settings))
        let redraw = try #require(XYRotationPlotComputation.plotData(.rxyVsPhi, ingestion: input, settings: settings))
        #expect(fresh.manifestPayload == redraw.manifestPayload)
    }

    @Test("No sweeps gives no plot")
    func emptyIngestion() {
        let empty = XYRotationIngestionResult()
        #expect(XYRotationPlotComputation.plotData(.rxxVsPhi, ingestion: empty, settings: settings) == nil)
        #expect(XYRotationPlotComputation.freshPlotData(.rxxVsPhi, ingestion: empty, settings: settings) == nil)
    }

    @Test("Title tokens carry sample, numeric values and test temperature")
    func titleTokens() {
        let hit = WorkflowMeasurementSearchHit(
            sidecarPath: "/data/a.dat.spinlab.json",
            measurementFilePath: "/data/a.dat",
            sourceFilePath: "/data/a.dat",
            workflowID: "xy-rotation",
            workflowDisplayName: "XY Rotation",
            workflowCanonicalID: "xy-rotation",
            batchID: "PN120",
            sampleKey: "PN120|a|STO|001",
            sampleSubstrate: "STO001",
            conditions: ["temperature": "10K"],
            channels: [],
            appliedAt: .distantPast
        )
        let tokens = XYRotationPlotComputation.titleTokens(hit: hit, numericDisplay: ["厚度": "5nm"])
        #expect(tokens["sample"] == hit.sampleBatchAndSubstrate)
        #expect(tokens["厚度"] == "5nm")
        #expect(tokens["测试温度"] == "10K")
    }
}
