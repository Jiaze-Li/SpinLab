import Testing
import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

/// The IV computation gives the same plot data as the renderer path the Workbench used before (#455).
@Suite("IV plot computation")
struct IVPlotComputationTests {

    private func sweep(_ id: String, scale: Double, device: String = "d") -> IVSweep {
        IVSweep(
            stem: id,
            temperatureK: 5,
            fieldT: 0,
            current: [0, 1, 2, 3],
            ch1X: [0, 1, 4, 9].map { $0 * scale },
            ch1Y: [0, 0.5, 2, 4.5].map { $0 * scale },
            ch2X: [0, 2, 8, 18].map { $0 * scale },
            ch2Y: [0, 0.25, 1, 2.25].map { $0 * scale },
            measurementFilePath: "/tmp/\(id).csv",
            sampleMetadata: ["device": device]
        )
    }

    private var ingestion: IVIngestionResult {
        IVIngestionResult(sweeps: [sweep("a", scale: 1), sweep("b", scale: 2), sweep("c", scale: 3)], device: "d")
    }

    private func renderer(_ settings: IVPlotComputation.Settings, seriesOrder: [String]?) -> IVPlotRenderer {
        var renderer = IVPlotRenderer()
        renderer.workflowID = settings.workflowID
        renderer.titleTemplate = settings.titleTemplate
        renderer.titleTokens = settings.titleTokens
        renderer.seriesOrder = seriesOrder
        renderer.ch1Component = settings.ch1Component
        renderer.ch2Component = settings.ch2Component
        renderer.xCurrentBasis = settings.xCurrentBasis
        renderer.fitMode = settings.fitMode
        renderer.zeroAtCurrentOrigin = settings.zeroAtCurrentOrigin
        renderer.angularPlotEnabled = settings.angularPlotEnabled
        renderer.angularFitMode = settings.angularFitMode
        renderer.angularFitFold = settings.angularFitFold
        renderer.minGapFraction = settings.zeroAtCurrentOrigin ? 0 : settings.minGapFraction
        return renderer
    }

    @Test("Both tabs match the renderer, with order, hidden curves and a fit")
    func tabsMatchRenderer() throws {
        let input = ingestion
        let settings = IVPlotComputation.Settings(
            ch1Component: .y, ch2Component: .x, xCurrentBasis: .rms, fitMode: .two,
            minGapFraction: 0.3, titleTemplate: "#tab #device", titleTokens: ["sample": "S1"]
        )
        let order = ["/tmp/c.csv", "/tmp/a.csv", "/tmp/b.csv"]
        let hidden = ["/tmp/b.csv"]

        var first = renderer(settings, seriesOrder: order)
        let firstPayloads = first.makeFirstHarmonicPayloads(
            sweeps: input.sweeps, device: input.device, hiddenSeriesKeys: hidden
        )
        let expectedFirst = try #require(firstPayloads)
        let actualFirst = try #require(IVPlotComputation.plotData(
            .voltage, ingestion: input, settings: settings, seriesOrder: order, hiddenSeriesKeys: hidden
        ))
        #expect(actualFirst.manifestPayload == expectedFirst.manifestPayload)
        #expect(actualFirst.displayPayload == expectedFirst.displayPayload)
        #expect(actualFirst.warnings == expectedFirst.warnings)

        var second = renderer(settings, seriesOrder: order)
        let secondPayloads = second.makeSecondHarmonicPayloads(
            sweeps: input.sweeps, device: input.device, hiddenSeriesKeys: hidden
        )
        let expectedSecond = try #require(secondPayloads)
        let actualSecond = try #require(IVPlotComputation.plotData(
            .resistance, ingestion: input, settings: settings, seriesOrder: order, hiddenSeriesKeys: hidden
        ))
        #expect(actualSecond.manifestPayload == expectedSecond.manifestPayload)
        #expect(actualSecond.displayPayload == expectedSecond.displayPayload)
    }

    @Test("Zero at I=0 turns stacking off without changing the stored gap")
    func zeroAtOriginSuppressesGap() throws {
        var settings = IVPlotComputation.Settings(fitMode: .one, zeroAtCurrentOrigin: true, minGapFraction: 0.5)
        #expect(IVPlotComputation.effectiveGap(settings) == 0)
        let zeroed = try #require(IVPlotComputation.plotData(.voltage, ingestion: ingestion, settings: settings))
        settings.minGapFraction = 0
        let unstacked = try #require(IVPlotComputation.plotData(.voltage, ingestion: ingestion, settings: settings))
        #expect(zeroed.displayPayload == unstacked.displayPayload)
        settings.zeroAtCurrentOrigin = false
        settings.minGapFraction = 0.5
        #expect(IVPlotComputation.effectiveGap(settings) == 0.5)
    }

    @Test("Angular plot replaces the curve plot as in the renderer")
    func angularPlotMatchesRenderer() {
        let input = IVIngestionResult(
            sweeps: [sweep("a", scale: 1, device: "0deg"), sweep("b", scale: 2, device: "45deg"), sweep("c", scale: 3, device: "90deg")],
            device: "d"
        )
        let settings = IVPlotComputation.Settings(fitMode: .two, angularPlotEnabled: true)
        var expected = renderer(settings, seriesOrder: nil)
        let expectedPayload = expected.makeFirstHarmonicPayloads(sweeps: input.sweeps, device: input.device)
        let actual = IVPlotComputation.plotData(.voltage, ingestion: input, settings: settings)
        #expect(actual?.manifestPayload == expectedPayload?.manifestPayload)
        #expect(actual?.displayPayload == expectedPayload?.displayPayload)
    }

    @Test("Title tokens carry sample, numeric values and test temperature")
    func titleTokens() {
        let hit = WorkflowMeasurementSearchHit(
            sidecarPath: "/tmp/a.csv.spinlab.json",
            measurementFilePath: "/tmp/a.csv",
            sourceFilePath: "/tmp/a.csv",
            workflowID: "iv",
            workflowDisplayName: "IV",
            workflowCanonicalID: "iv",
            batchID: "PN120",
            sampleKey: "PN120|a|STO|001",
            sampleSubstrate: "STO001",
            conditions: ["temperature": "5K"],
            channels: [],
            appliedAt: .distantPast
        )
        let tokens = IVPlotComputation.titleTokens(hit: hit, numericDisplay: ["厚度": "5nm"])
        #expect(tokens["sample"] == hit.sampleBatchAndSubstrate)
        #expect(tokens["厚度"] == "5nm")
        #expect(tokens["测试温度"] == "5K")
    }

    @Test("IV and XY Rotation share identical titleTokens semantics across edge cases")
    func titleTokensParityWithXYRotation() {
        func makeHit(conditions: [String: String]) -> WorkflowMeasurementSearchHit {
            WorkflowMeasurementSearchHit(
                sidecarPath: "/tmp/a.csv.spinlab.json",
                measurementFilePath: "/tmp/a.csv",
                sourceFilePath: "/tmp/a.csv",
                workflowID: "iv",
                workflowDisplayName: "IV",
                workflowCanonicalID: "iv",
                batchID: "PN120",
                sampleKey: "PN120|a|STO|001",
                sampleSubstrate: "STO001",
                conditions: conditions,
                channels: [],
                appliedAt: .distantPast
            )
        }

        let baseHit = makeHit(conditions: [:])
        let defaultSample = baseHit.sampleBatchAndSubstrate

        let cases: [(conditions: [String: String], numericDisplay: [String: String], expected: [String: String])] = [
            // Standard hit
            (["temperature": "5K"], ["厚度": "5nm"], ["sample": defaultSample, "厚度": "5nm", "测试温度": "5K"]),
            // Empty temperature omitted
            (["temperature": ""], ["厚度": "5nm"], ["sample": defaultSample, "厚度": "5nm"]),
            // Missing temperature omitted
            ([:], ["厚度": "5nm"], ["sample": defaultSample, "厚度": "5nm"]),
            // numericDisplay overrides sample
            (["temperature": "5K"], ["sample": "override", "厚度": "5nm"], ["sample": "override", "厚度": "5nm", "测试温度": "5K"]),
            // non-empty condition temperature overrides numericDisplay 测试温度
            (["temperature": "10K"], ["测试温度": "300K"], ["sample": defaultSample, "测试温度": "10K"]),
            // empty condition temperature preserves numericDisplay 测试温度
            (["temperature": ""], ["测试温度": "300K"], ["sample": defaultSample, "测试温度": "300K"]),
        ]

        for entry in cases {
            let hit = makeHit(conditions: entry.conditions)
            let shared = WorkbenchTitleResolver.tokens(hit: hit, numericDisplay: entry.numericDisplay)
            let iv = IVPlotComputation.titleTokens(hit: hit, numericDisplay: entry.numericDisplay)
            let xy = XYRotationPlotComputation.titleTokens(hit: hit, numericDisplay: entry.numericDisplay)
            #expect(shared == entry.expected)
            #expect(iv == shared)
            #expect(xy == shared)
        }
    }
}
