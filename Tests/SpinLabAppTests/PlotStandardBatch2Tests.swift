import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SpinLabApp

@Suite("Plot Standard Batch 2 (#918)")
struct PlotStandardBatch2Tests {

    private func pngSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return (img.width, img.height)
    }

    private func isPDF(_ data: Data) -> Bool {
        data.starts(with: Data("%PDF-".utf8))
    }

    private func makeXYSweep(temp: Double, includeXY: Bool) -> XYRotationAngleSweep {
        let angles = stride(from: 0.0, through: 360.0, by: 30.0).map { $0 }
        let rxx = angles.map { 10.0 + 0.5 * cos($0 * 2.0 * .pi / 180.0) }
        let rxy: [Double]? = includeXY ? angles.map { 0.2 * sin($0 * 2.0 * .pi / 180.0) } : nil
        return XYRotationAngleSweep(
            temperatureK: temp,
            stem: "sweep_\(Int(temp))K",
            sourceKind: .dat,
            angleDeg: angles,
            resistanceXX: rxx,
            resistanceXY: rxy,
            defaultPhiOffset: 0,
            measurementFilePath: "/tmp/sweep_\(Int(temp))K.dat"
        )
    }

    // MARK: - 1. XY Rotation Combined Figure

    @Test("XYRotationWorkbenchTab.combined exists and is the default tab")
    @MainActor
    func xyCombinedIsDefaultTab() {
        #expect(XYRotationWorkbenchTab.combined.displayName == "Rxx + Rxy vs φ")
        #expect(XYRotationWorkbenchTab.allCases.first == .combined)
        let store = XYRotationWorkspaceStore(workflowID: "XYRotation")
        #expect(store.tabs.activeTab == .combined)
    }

    @Test("XYRotation combinedPlotData configures 0-360° with 90° ticks and omits missing Rxy panel")
    func xyCombinedPlotDataAndMissingRxy() throws {
        let both = XYRotationIngestionResult(
            sweeps: [makeXYSweep(temp: 10, includeXY: true), makeXYSweep(temp: 50, includeXY: true)],
            device: "0deg"
        )
        let settings = XYRotationPlotComputation.Settings()
        let combined = try #require(XYRotationPlotComputation.combinedPlotData(ingestion: both, settings: settings))
        #expect(combined.rxx.displayPayload.styleParams["xTickStep"] == "90")
        #expect(combined.rxx.baseOptions.fixedXMin == 0)
        #expect(combined.rxx.baseOptions.fixedXMax == 360)
        let rxy = try #require(combined.rxy)
        #expect(rxy.displayPayload.styleParams["xTickStep"] == "90")
        #expect(rxy.baseOptions.fixedXMin == 0)
        #expect(rxy.baseOptions.fixedXMax == 360)

        let rxxOnly = XYRotationIngestionResult(
            sweeps: [makeXYSweep(temp: 10, includeXY: false), makeXYSweep(temp: 50, includeXY: false)],
            device: "0deg"
        )
        let single = try #require(XYRotationPlotComputation.combinedPlotData(ingestion: rxxOnly, settings: settings))
        #expect(single.rxy == nil)
    }

    @Test("WorkbenchMultiPanelRenderer stacks Rxx above Rxy and falls back when bottom is nil")
    func multiPanelVerticalRender() throws {
        let both = XYRotationIngestionResult(
            sweeps: [makeXYSweep(temp: 10, includeXY: true), makeXYSweep(temp: 50, includeXY: true)],
            device: "0deg"
        )
        let combined = try #require(XYRotationPlotComputation.combinedPlotData(ingestion: both, settings: .init()))
        let rxyData = try #require(combined.rxy)

        let topOut = try WorkbenchRenderPipeline.render(.init(payload: combined.rxx.displayPayload, baseOptions: combined.rxx.baseOptions))
        let botOut = try WorkbenchRenderPipeline.render(.init(payload: rxyData.displayPayload, baseOptions: rxyData.baseOptions))

        let topPanel = WorkbenchMultiPanelRenderer.Panel(
            payload: topOut.displayPayload,
            options: combined.rxx.baseOptions,
            style: WorkbenchChartStyle.from(styleParams: topOut.displayPayload.styleParams),
            layout: topOut.layout
        )
        let botPanel = WorkbenchMultiPanelRenderer.Panel(
            payload: botOut.displayPayload,
            options: rxyData.baseOptions,
            style: WorkbenchChartStyle.from(styleParams: botOut.displayPayload.styleParams),
            layout: botOut.layout
        )

        let dual = try WorkbenchMultiPanelRenderer.renderVertical(top: topPanel, bottom: botPanel)
        let single = try WorkbenchMultiPanelRenderer.renderVertical(top: topPanel, bottom: nil)

        #expect(isPDF(dual.pdfData))
        #expect(isPDF(single.pdfData))
        let dualSize = try #require(pngSize(dual.imageData))
        let singleSize = try #require(pngSize(single.imageData))
        #expect(dualSize.height > singleSize.height)
    }

    // MARK: - 2. MR Percent & Temperature Stack

    @Test("MRPlotComputation computes MR(%), sorts coldest-to-hottest, stacks with Gap 0.3 and gradient labels")
    func mrPercentStackedAndStyled() throws {
        let field = [-1.0, -0.5, 0.0, 0.5, 1.0, 0.5, 0.0, -0.5, -1.0]
        let s100 = MRPlotComputation.MRSweep(
            temperatureK: 100, fieldT: field,
            resistanceOhm: [101.0, 100.5, 100.0, 100.5, 101.0, 100.5, 100.0, 100.5, 101.0],
            device: "0deg"
        )
        let s10 = MRPlotComputation.MRSweep(
            temperatureK: 10, fieldT: field,
            resistanceOhm: [204.0, 202.0, 200.0, 202.0, 204.0, 202.0, 200.0, 202.0, 204.0],
            device: "0deg"
        )
        let data = try #require(MRPlotComputation.plotData(sweeps: [s100, s10]))
        #expect(data.usedPercent == true)
        #expect(data.warnings.isEmpty)
        #expect(data.displayPayload.axisMapping.yField == "MR (%)")
        #expect(data.displayPayload.legendDimension == "Temperature (K)")
        #expect(data.displayPayload.series.count == 2)
        // Visual series are ordered hottest (top) to coldest (bottom) so coldest sits at offset 0.
        let coldest = try #require(data.displayPayload.series.first { $0.metadata["temperature"] == "10 K" })
        let hottest = try #require(data.displayPayload.series.first { $0.metadata["temperature"] == "100 K" })
        // Coldest curve starts at 0% (no offset); peak MR% = 100*(204-200)/200 = 2.0
        #expect(abs((coldest.y.max() ?? 0) - 2.0) < 1e-6)
        // Hottest curve shifted upward by max[0] - min[1] + 0.3 * P = 2.0 - 0 + 0.3 * 2.0 = 2.6
        #expect(abs((hottest.y.min() ?? 0) - 2.6) < 1e-6)

        let out = try #require(try MRPlotComputation.render(sweeps: [s100, s10]))
        #expect(isPDF(out.pdfData))
        let outColdest = try #require(out.displayPayload.series.first { $0.metadata["temperature"] == "10 K" })
        let outHottest = try #require(out.displayPayload.series.first { $0.metadata["temperature"] == "100 K" })
        #expect(outColdest.colorHex == "#1E3A8A")
        #expect(outHottest.colorHex == "#B91C1C")
        #expect(out.layout.curveEndLabels.count == 2)
        #expect(out.layout.legendBoxRect == nil)
    }

    @Test("MRPlotComputation falls back to resistance with warning when R(0) is unavailable")
    func mrFallbackWithoutZeroField() throws {
        let field = [0.5, 1.0, 2.0]
        let sweep = MRPlotComputation.MRSweep(
            temperatureK: 50, fieldT: field, resistanceOhm: [10.0, 10.2, 10.5], device: "0deg"
        )
        let data = try #require(MRPlotComputation.plotData(sweeps: [sweep]))
        #expect(data.usedPercent == false)
        #expect(!data.warnings.isEmpty)
        #expect(data.displayPayload.axisMapping.yField.contains("R_{xx}"))
        #expect(data.displayPayload.series[0].y == [10.0, 10.2, 10.5])
    }

    @Test("Single-sweep MR draws without vertical shift")
    func mrSingleSweepUnshifted() throws {
        let field = [-1.0, 0.0, 1.0]
        let sweep = MRPlotComputation.MRSweep(
            temperatureK: 20, fieldT: field, resistanceOhm: [102.0, 100.0, 102.0], device: "0deg"
        )
        let data = try #require(MRPlotComputation.plotData(sweeps: [sweep]))
        #expect(data.usedPercent == true)
        #expect(abs((data.displayPayload.series[0].y.min() ?? 99) - 0.0) < 1e-6)
        #expect(abs((data.displayPayload.series[0].y.max() ?? 0) - 2.0) < 1e-6)
    }

    // MARK: - 3. 1ω / 2ω / 3ω vs Device Angle with Polar Companion

    private func makeAngleComparisonResult(harmonic: Int, angles: [Double]) -> ThreeOmegaSampleComparison.Result {
        let points = angles.enumerated().map { idx, ang in
            ThreeOmegaSampleComparison.Point(
                device: "\(Int(ang))deg",
                angle: ang,
                temperatureK: 100,
                currentA: 0.001,
                frequencyHz: 17,
                value: idx % 2 == 0 ? 0.05 : -0.04,
                sourceRef: "file_\(harmonic)_\(idx).dat"
            )
        }
        let group = ThreeOmegaSampleComparison.Group(
            temperatureK: 100,
            currentA: 0.001,
            frequencyHz: 17,
            points: points
        )
        return ThreeOmegaSampleComparison.Result(
            signalHarmonic: harmonic,
            settings: ThreeOmegaSampleComparison.Settings(),
            comparableGroups: [group],
            notComparableGroups: [],
            deviceSeries: [],
            excludedFromAngleView: [],
            repeatsByGroup: [:],
            repeatsBySeries: [:],
            hasMultipleCurrents: false,
            hasMultipleFrequencies: false
        )
    }

    @Test("1w, 2w, and 3w angle comparison sets hollow black markers, 90° ticks, zero line, and polarCompanion when >= 3 angles")
    func threeOmegaAngleComparisonHarmonicsAndPolar() throws {
        let renderer = ThreeOmegaPlotRenderer()
        for h in [1, 2, 3] {
            let res3 = makeAngleComparisonResult(harmonic: h, angles: [0, 90, 180, 270])
            let payload3 = try #require(renderer.makeSampleComparisonPayload(result: res3, view: .byTemperature, device: "angle_sweep", method: .highField))
            #expect(payload3.styleParams["xTickStep"] == "90")
            #expect(payload3.styleParams["showZeroYLine"] == "true")
            #expect(payload3.styleParams["polarCompanion"] == "true")
            #expect(payload3.series[0].hollowMarkers == true)
            #expect(payload3.series[0].colorHex == "#000000")
            #expect(payload3.axisMapping.yField.contains("\(h)ω"))

            let baseOpts = WorkbenchChartRenderer.Options(width: 800, height: 600, fixedXMin: 0, fixedXMax: 360)
            let out3 = try WorkbenchRenderPipeline.render(.init(payload: payload3, baseOptions: baseOpts))
            #expect(isPDF(out3.pdfData))
            let size3 = try #require(pngSize(out3.imageData))
            // Polar companion widens canvas beyond base width
            #expect(size3.width > 800 * Int(baseOpts.pixelScale))
            #expect(out3.layout.rendererSize.width > 800)

            let res2 = makeAngleComparisonResult(harmonic: h, angles: [0, 90])
            let payload2 = try #require(renderer.makeSampleComparisonPayload(result: res2, view: .byTemperature, device: "angle_sweep", method: .highField))
            #expect(payload2.styleParams["polarCompanion"] == nil)
            let out2 = try WorkbenchRenderPipeline.render(.init(payload: payload2, baseOptions: baseOpts))
            let size2 = try #require(pngSize(out2.imageData))
            #expect(size2.width == 800 * Int(baseOpts.pixelScale))
        }
    }
}
