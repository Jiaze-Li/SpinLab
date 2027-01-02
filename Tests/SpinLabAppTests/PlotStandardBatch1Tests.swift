import CoreGraphics
import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("Plot standard batch 1 (#918)")
struct PlotStandardBatch1Tests {

    // MARK: - 1. Gap 0.3 defaults

    @Test("New-session Gap defaults are 0.3 for AHE, XY Rotation, and 3ω; 0 for RT and IV")
    @MainActor
    func gapDefaultsMatchPlotStandard() throws {
        let ahe = AHEWorkspaceStore(workflowID: "ahe")
        let xy = XYRotationWorkspaceStore(workflowID: "xy_rotation")
        let threeOmega = ThreeOmegaWorkspaceStore(workflowID: "3w")
        let rt = RTWorkspaceStore(workflowID: "rt")
        let iv = IVWorkspaceStore(workflowID: "iv")

        #expect(ahe.minGapFraction == 0.3)
        #expect(xy.minGapFraction == 0.3)
        #expect(threeOmega.minGapFraction == 0.3)
        #expect(rt.minGapFraction == 0.0)
        #expect(iv.minGapFraction == 0.0)

        #expect(XYRotationPlotComputation.Settings().minGapFraction == 0.3)
        #expect(XYRotationPlotRenderer().minGapFraction == 0.3)
        #expect(ThreeOmegaPlotRenderer().minGapFraction == 0.3)

        let gapRequest = try ThreeOmegaStandardFigureRun.parseRequest(views: nil, with: nil, offset: "gap")
        #expect(gapRequest.offsetGapFraction == 0.3)
    }

    @Test("AHE payload builders default to Gap 0.3 stacking")
    func aheBuildersDefaultToGap03() {
        let ingestion = AHEIngestionResult(
            defaultAxisMapping: WorkbenchAxisMapping(
                xField: AHEAxisDetector.displayXField,
                yField: AHEAxisDetector.displayYField
            ),
            series: [
                WorkbenchPlotSeries(label: "300 K", x: [-1, 0, 1], y: [0, 1, 2], sourceRef: "s1", sampleID: "s1"),
                WorkbenchPlotSeries(label: "10 K", x: [-1, 0, 1], y: [0, 1, 2], sourceRef: "s2", sampleID: "s2"),
            ],
            sourceFiles: ["s1", "s2"],
            warnings: []
        )
        let fromUseCase = BuildAHEPlotPayloadUseCase().executePayloads(ingestion: ingestion, title: "AHE")
        let fromComputation = AHEPlotComputation.payloads(ingestion: ingestion, title: "AHE")

        let expectedOffsets = SeriesVisualPlanner.uniformGapOffsets(
            yValues: [[0, 1, 2], [0, 1, 2]],
            gapFraction: 0.3
        )
        #expect(expectedOffsets[1] > 0)
        #expect(fromUseCase.displayPayload.series.first?.y != fromUseCase.manifestPayload.series.first?.y)
        #expect(fromComputation.displayPayload.series.first?.y != fromComputation.manifestPayload.series.first?.y)
    }

    @Test("Legacy Pack JSON missing minGapFraction still decodes to 0.15")
    func legacyPackMissingGapStillDecodesTo015() throws {
        let legacyJSON = """
        {
            "titleTemplate": "#tab #device #sample",
            "showPlotGrid": true,
            "legendAnchor": "",
            "seriesRenderMode": "line",
            "chartStyleOverrides": {},
            "tabStates": {},
            "cachedSearchResults": [],
            "selectedSearchResultIDs": [],
            "searchQueryText": ""
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(AHEPackConfig.self, from: legacyJSON)
        #expect(decoded.minGapFraction == 0.15)
    }

    // MARK: - 2. Temperature blue-to-red gradient & right-end curve labels

    @Test("PlotColorPalette gradient matches the 6-stop blue-to-red standard")
    func temperatureGradientStops() {
        #expect(PlotColorPalette.gradientHex(at: 0.0) == "#1E3A8A")
        #expect(PlotColorPalette.gradientHex(at: 0.2) == "#2563EB")
        #expect(PlotColorPalette.gradientHex(at: 0.4) == "#0891B2")
        #expect(PlotColorPalette.gradientHex(at: 0.6) == "#059669")
        #expect(PlotColorPalette.gradientHex(at: 0.8) == "#EA580C")
        #expect(PlotColorPalette.gradientHex(at: 1.0) == "#B91C1C")

        let map = PlotColorPalette.temperatureColorMap(for: [300, 10, 100])
        #expect(map[10] == "#1E3A8A")
        #expect(map[300] == "#B91C1C")
        #expect(map[100] == PlotColorPalette.gradientHex(at: 0.5))

        let single = PlotColorPalette.temperatureColorMap(for: [50])
        #expect(single[50] == "#1E3A8A")
    }

    @Test("WorkbenchChartRenderer honors explicit colorHex and shade")
    func rendererHonorsColorHex() throws {
        let base = WorkbenchPlotSeries(label: "cold", x: [0, 1], y: [0, 1], colorHex: "#1E3A8A")
        let cg = WorkbenchChartRenderer.color(of: base, at: 3)
        let components = try #require(cg.components)
        #expect(abs(components[0] - Double(0x1E) / 255.0) < 0.01)
        #expect(abs(components[1] - Double(0x3A) / 255.0) < 0.01)
        #expect(abs(components[2] - Double(0x8A) / 255.0) < 0.01)

        var shaded = base
        shaded.colorShade = 0.5
        let shadedCG = WorkbenchChartRenderer.color(of: shaded, at: 3)
        let shadedComponents = try #require(shadedCG.components)
        #expect(shadedComponents[0] > components[0])
    }

    @Test("Multi-temperature payload gets blue-to-red gradient and right-end labels without legend box")
    func temperaturePayloadUsesGradientAndEndLabels() throws {
        let payload = WorkbenchPlotPayload(
            workflowID: "AHE",
            workflowDisplayName: "AHE",
            title: "AHE",
            axisMapping: WorkbenchAxisMapping(xField: "μ₀H (T)", yField: "R_{AHE} (Ω)"),
            series: [
                WorkbenchPlotSeries(
                    label: "300 K", x: [-1, 0, 1], y: [4, 4.2, 4.5],
                    sourceRef: "s300", sampleID: "s300",
                    metadata: ["temperature": "300 K", WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey: "id-300"]
                ),
                WorkbenchPlotSeries(
                    label: "10 K", x: [-1, 0, 1], y: [0, 0.2, 0.5],
                    sourceRef: "s10", sampleID: "s10",
                    metadata: ["temperature": "10 K", WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey: "id-10"]
                ),
                WorkbenchPlotSeries(
                    label: "100 K", x: [-1, 0, 1], y: [2, 2.2, 2.5],
                    sourceRef: "s100", sampleID: "s100",
                    metadata: ["temperature": "100 K", WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey: "id-100"]
                ),
            ],
            seriesReorderable: true
        )

        let out = try WorkbenchRenderPipeline.render(WorkbenchRenderPipeline.Input(payload: payload))
        #expect(!out.imageData.isEmpty)
        #expect(!out.pdfData.isEmpty)

        // Colors assigned by temperature ascending, independent of array order.
        let byTemp = Dictionary(uniqueKeysWithValues: out.displayPayload.series.map { ($0.sourceRef ?? "", $0.colorHex) })
        #expect(byTemp["s10"] == "#1E3A8A")
        #expect(byTemp["s300"] == "#B91C1C")
        #expect(byTemp["s100"] == PlotColorPalette.gradientHex(at: 0.5))

        // Right-end labels replace legend box while legendRows preserves identity order.
        #expect(out.layout.curveEndLabels.count == 3)
        #expect(out.layout.legendBoxRect == nil)
        #expect(out.layout.legendRows.map(\.identityKey) == ["id-300", "id-10", "id-100"])
        for lbl in out.layout.curveEndLabels {
            #expect(lbl.rightAnchor.x <= out.layout.plotRect.maxX)
            #expect(lbl.rightAnchor.x >= out.layout.plotRect.maxX - 16)
            #expect(lbl.rightAnchor.y >= out.layout.plotRect.minY)
            #expect(lbl.rightAnchor.y <= out.layout.plotRect.maxY)
        }
        let sortedY = out.layout.curveEndLabels.map(\.rightAnchor.y).sorted()
        for i in 1..<sortedY.count {
            #expect(sortedY[i] - sortedY[i - 1] >= 10)
        }
    }

    @Test("Non-temperature payload keeps default series palette and legend box")
    func nonTemperaturePayloadKeepsLegendBox() throws {
        let payload = WorkbenchPlotPayload(
            workflowID: "3w",
            workflowDisplayName: "3w",
            title: "3w",
            axisMapping: WorkbenchAxisMapping(xField: "μ₀H (T)", yField: "R (Ω)"),
            series: [
                WorkbenchPlotSeries(
                    label: "0°", x: [-1, 0, 1], y: [0, 1, 0],
                    sourceRef: "d0", sampleID: "d0",
                    metadata: ["device": "0deg", "temperature": "300 K", WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey: "id-0"]
                ),
                WorkbenchPlotSeries(
                    label: "90°", x: [-1, 0, 1], y: [0, -1, 0],
                    sourceRef: "d90", sampleID: "d90",
                    metadata: ["device": "90deg", "temperature": "300 K", WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey: "id-90"]
                ),
            ]
        )

        let out = try WorkbenchRenderPipeline.render(WorkbenchRenderPipeline.Input(payload: payload))
        #expect(out.displayPayload.series.allSatisfy { $0.colorHex == nil })
        #expect(out.layout.curveEndLabels.isEmpty)
        #expect(out.layout.legendBoxRect != nil)
    }

    // MARK: - 3. I–V linear fit & hollow markers

    @Test("IVWorkspaceStore defaults to scatter render mode for hollow markers")
    @MainActor
    func ivStoreDefaultsToScatter() {
        let store = IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue)
        #expect(store.tabs.seriesRenderMode == .scatter)
    }

    @Test("I–V 1st/I with fitMode .none draws hollow markers and black dashed linear fit overlay")
    func ivFirstHarmonicAddsLinearFitOverlay() throws {
        let sweep = IVSweep(
            stem: "iv_test",
            temperatureK: 300,
            fieldT: 0,
            current: [-0.002, -0.001, 0, 0.001, 0.002],
            ch1X: [-0.004, -0.002, 0.0002, 0.002, 0.004],
            ch1Y: [0, 0, 0, 0, 0],
            ch2X: [0.0004, 0.0001, 0, 0.0001, 0.0004],
            ch2Y: [0, 0, 0, 0, 0],
            measurementFilePath: "/tmp/iv_test.lvm",
            sampleMetadata: ["temperature": "300 K"]
        )
        var renderer = IVPlotRenderer()
        renderer.minGapFraction = 0.0
        let firstRaw = renderer.makeFirstHarmonicPayloads(sweeps: [sweep], device: "0deg")
        let first = try #require(firstRaw)
        let baseSeries = try #require(first.displayPayload.series.first)
        #expect(baseSeries.renderMode == .scatter)
        #expect(baseSeries.hollowMarkers == true)

        let fitOverlay = try #require(first.displayPayload.seriesOverlays.first { $0.overlayIdentityKey.hasSuffix("#ivLinearFit") })
        #expect(fitOverlay.series.renderMode == .line)
        #expect(fitOverlay.series.renderModeLocked == true)
        #expect(fitOverlay.series.dashed == true)
        #expect(fitOverlay.series.colorHex == "#000000")

        let expectedFit = try #require(RawPlotLoop.ivLinearFit(current: baseSeries.x, values: baseSeries.y))
        let xMin = try #require(baseSeries.x.min())
        let xMax = try #require(baseSeries.x.max())
        #expect(fitOverlay.series.x == [xMin, xMax])
        #expect(abs(fitOverlay.series.y[0] - (expectedFit.slope * xMin + expectedFit.intercept)) < 1e-9)
        #expect(abs(fitOverlay.series.y[1] - (expectedFit.slope * xMax + expectedFit.intercept)) < 1e-9)

        // 2nd / I does not attach automatic linear fit.
        let secondRaw = renderer.makeSecondHarmonicPayloads(sweeps: [sweep], device: "0deg")
        let second = try #require(secondRaw)
        #expect(second.displayPayload.seriesOverlays.isEmpty)

        // Power-law fit mode does not duplicate #ivLinearFit.
        renderer.fitMode = .one
        let powerLawRaw = renderer.makeFirstHarmonicPayloads(sweeps: [sweep], device: "0deg")
        let powerLaw = try #require(powerLawRaw)
        #expect(!powerLaw.displayPayload.seriesOverlays.contains { $0.overlayIdentityKey.hasSuffix("#ivLinearFit") })
    }
}
