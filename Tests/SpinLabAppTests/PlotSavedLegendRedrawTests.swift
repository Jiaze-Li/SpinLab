import XCTest
@testable import SpinLabApp

/// #663: a saved Plot redrawn later (for example its PDF export) looks like its saved picture.
/// A Plot saved now records that the automatic legend rule placed the legend; a stored Plot
/// without that mark (saved before the rule) is redrawn with the legend top-right, as it was saved.
@MainActor
final class PlotSavedLegendRedrawTests: XCTestCase {
    private func series() -> [WorkbenchPlotSeries] {
        let xs = stride(from: -1.0, through: 1.0, by: 0.1).map { $0 }
        func make(_ label: String, _ ys: [Double], _ key: String) -> WorkbenchPlotSeries {
            WorkbenchPlotSeries(
                label: label, x: xs, y: ys, sourceRef: "ds-\(key)", sampleID: key,
                metadata: [WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey: key]
            )
        }
        // Both curves peak at the right end, so a top-right legend would hide them.
        return [make("A", xs.map { $0 * 4 }, "a"), make("B", xs.map { $0 * 3 + 1 }, "b")]
    }

    private func encoded(legendAnchor: String, point: CGPointCodable? = nil) throws -> XYCurvesPlotCodec.StoredPlot {
        let curves = series()
        let bindings = curves.map {
            XYCurvesPlotCodec.CurveBinding(
                identityKey: $0.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey] ?? "",
                sampleUID: "u", datasetID: $0.sourceRef ?? "", channelID: "ch1"
            )
        }
        let content = try XYCurvesPlotCodec.encode(
            series: curves, bindings: bindings, inputs: [], sampleUIDsByDataset: [:], png: Data([1]),
            title: "T", resolvedTitle: "T", xAxisLabel: "B", yAxisLabel: "V",
            science: .init(methodID: "ahe_ordinary_hall_linear_v1", fieldUnit: .tesla, minGapFraction: 0),
            display: TabRenderState(legendPoint: point), showPlotGrid: false, legendAnchor: legendAnchor,
            chartStyleOverrides: [:], globalPlotDefaults: [:], workflowID: "ahe", workflowLabel: "AHE",
            channelSummary: "ch1", savedAt: Date(timeIntervalSince1970: 0), appVersion: "test"
        )
        return try XYCurvesPlotCodec.decode(files: Dictionary(uniqueKeysWithValues: content.files.map { ($0.name, $0.data) }))
    }

    /// What the Workbench draws for the same data with the given legend anchor.
    private func workbenchPicture(_ stored: XYCurvesPlotCodec.StoredPlot, anchor: String) throws -> WorkbenchRenderPipeline.Output {
        let m = stored.manifest
        let plan = SeriesVisualPlanner.plan(SeriesVisualPlanningInput(
            series: stored.series, visualSeriesOrder: m.display.seriesOrder, hiddenSeriesKeys: m.display.hiddenSeriesKeys,
            stackingPolicy: .uniformGapVertical(gapFraction: m.science.minGapFraction)))
        let payloads = BuildAHEPlotPayloadUseCase().payloads(plan: plan, fieldUnit: .tesla, title: m.resolvedTitle)
        let tabs = TabRenderManager<AHEWorkbenchTab>(defaultTab: .ahe, showPlotGrid: m.showPlotGrid)
        tabs.legendAnchor = anchor
        tabs.restoreStates([AHEWorkbenchTab.ahe.rawValue: m.display], keepTitles: true) { AHEWorkbenchTab(rawValue: $0) }
        return try WorkbenchRenderPipeline.render(tabs.buildPipelineInput(payload: payloads.displayPayload, globalPlotDefaults: [:], for: .ahe))
    }

    func testNewSaveRecordsTheMarkAndRedrawMatchesThePicture() throws {
        let stored = try encoded(legendAnchor: "")
        XCTAssertEqual(stored.manifest.legendAutoPlaced, true)
        let picture = try workbenchPicture(stored, anchor: "")
        let redraw = try XYCurvesPlotCodec.render(stored: stored, styleDefaults: [:])
        XCTAssertEqual(redraw.imageData, picture.imageData)
        XCTAssertEqual(redraw.layout.legendBoxRect, picture.layout.legendBoxRect)
        // Fixture check: the legacy top-right position is a different picture.
        let legacy = try workbenchPicture(stored, anchor: "top-right")
        XCTAssertNotEqual(legacy.layout.legendBoxRect, picture.layout.legendBoxRect)
    }

    func testStoredPlotWithoutTheMarkRedrawsTopRightAsBefore() throws {
        // An old manifest has no `legendAutoPlaced` key: remove it from a fresh one.
        let fresh = try encoded(legendAnchor: "")
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var json = try JSONSerialization.jsonObject(with: encoder.encode(fresh.manifest)) as! [String: Any]
        json.removeValue(forKey: "legendAutoPlaced")
        let oldData = try JSONSerialization.data(withJSONObject: json)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(XYCurvesPlotCodec.Manifest.self, from: oldData)
        XCTAssertNil(old.legendAutoPlaced)
        let stored = XYCurvesPlotCodec.StoredPlot(manifest: old, series: fresh.series, png: fresh.png)
        let redraw = try XYCurvesPlotCodec.render(stored: stored, styleDefaults: [:])
        let before = try workbenchPicture(stored, anchor: "top-right")
        XCTAssertEqual(redraw.imageData, before.imageData)
        XCTAssertEqual(redraw.layout.legendBoxRect, before.layout.legendBoxRect)
    }

    func testChosenAnchorAndDraggedPointAreNotMarked() throws {
        let chosen = try encoded(legendAnchor: "bottom-left")
        XCTAssertEqual(chosen.manifest.legendAutoPlaced, false)
        XCTAssertEqual(chosen.manifest.redrawLegendAnchor, "bottom-left")
        let dragged = try encoded(legendAnchor: "", point: CGPointCodable(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertEqual(dragged.manifest.legendAutoPlaced, false)
    }
}
