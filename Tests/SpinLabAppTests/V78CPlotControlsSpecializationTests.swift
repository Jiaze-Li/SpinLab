import CoreGraphics
import Foundation
import Testing
@testable import SpinLabApp

/// Gate 7.8C — Plot Controls specialization guards that behaviour tests cannot reach.
/// See MODULE_BOUNDARIES.md (§ Control-path specialization) and PLOT_SYSTEM.md.

// MARK: - Source helpers

private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()   // SpinLabAppTests
    .deletingLastPathComponent()   // Tests
    .deletingLastPathComponent()   // repo root

private func loadWorkbenchSource(_ filename: String) throws -> String {
    let path: String
    switch filename {
    case "RSMViewSelector.swift":
        path = "Sources/SpinLabApp/Workbench/V3/Heatmap/RSM/RSMViewSelector.swift"
    case "WorkbenchAxisRangeControls.swift":
        path = "Sources/SpinLabApp/Workbench/Modules/PlotSystem/Controls/CartesianXY/WorkbenchAxisRangeControls.swift"
    default:
        path = "Sources/SpinLabApp/Features/Workbench/\(filename)"
    }
    return try String(contentsOf: repoRoot.appendingPathComponent(path), encoding: .utf8)
}

// MARK: - Shared controls wiring

@Suite("V7.8C shared plot controls wiring", .rulesGlobalState)
struct V78CSharedPlotControlsTests {

    @Test("AxisRangeFieldRow builds min/max via the validated PlotAxisBoundField leaf")
    func axisRangeFieldRowUsesSharedLeaf() throws {
        let source = try loadWorkbenchSource("WorkbenchAxisRangeControls.swift")
        #expect(source.contains("PlotAxisBoundField("),
                "AxisRangeFieldRow must build its min/max fields via the shared leaf, which rejects invalid bounds")
    }

    /// SwiftUI view wiring has no behaviour-test seam; capture/restore itself is covered by
    /// `WorkbenchActiveTabPersistenceTests`.
    @Test("Multi-tab workflow views select tabs through the shared remembering picker", arguments: [
        "IVWorkspaceView.swift", "XYRotationWorkspaceView.swift", "ThreeOmegaWorkspaceView.swift"
    ])
    func multiTabViewsUseSharedTabPicker(filename: String) throws {
        let source = try loadWorkbenchSource(filename)
        #expect(source.contains("WorkbenchWorkflowTabPicker("))
        #expect(!source.contains("WorkbenchPlotTabPicker("),
                "a view that mounts the raw picker would skip the shared save request")
    }

    @Test("IVWorkspaceStore.swift renders through TabRenderManager buildPipelineInput")
    func ivStoreUsesBuildPipelineInput() throws {
        let source = try loadWorkbenchSource("IVWorkspaceStore.swift")
        #expect(source.contains("tabs.buildPipelineInput("),
                "IV rerender must route payloads through TabRenderManager.buildPipelineInput with captured display state")
        #expect(source.contains("payload: displayPayload"),
                "IV rerender must build the pipeline from the stacked display payload")
        #expect(source.contains("tabState: tabState"),
                "IV rerender must capture the current tab display state before rendering")
        #expect(source.contains("legendAnchor: tabs.legendAnchor"),
                "IV rerender must pass shell-level legend anchoring into the render input")
        #expect(source.contains("manifestPayload: manifestPayload"),
                "IV rerender must preserve the manifest payload separately from the display payload")
        #expect(source.contains("displayPayload: displayPayload"),
                "IV rerender must store the stacked display payload for export")
    }
}

// MARK: - Standard plot controls ownership

@MainActor
@Suite("Standard plot controls ownership boundary", .rulesGlobalState)
struct V538StoreDrivenPlotControlsBoundaryTests {

    @Test("Heatmap workflow stores do not adopt Cartesian XY plotting state")
    func heatmapStoresAreNotCartesian() {
        let workbench = SpinLabAppState().workbench
        let heatmapStores: [Any] = [workbench.rsmWorkspace, workbench.afmWorkspace]
        for store in heatmapStores {
            #expect(!(store is any WorkbenchCartesianXYPlottingStore), "\(type(of: store))")
        }
    }

    @Test("Only the shared adapter derives the standard Cartesian controls model from a store")
    func perWorkflowViewsDoNotDuplicateStandardFieldForwarding() throws {
        let sources = repoRoot.appendingPathComponent("Sources/SpinLabApp")
        let sites = try swiftFileNames(containing: "CartesianXYControlsModel(", under: sources)
        #expect(sites == ["WorkbenchStandardControlsAdapter.swift"], "found: \(sites)")
    }
}

// MARK: - RSM view selection and heatmap behaviour

@Suite("V7.8C RSM heatmap plot controls path", .rulesGlobalState)
struct V78CRSMPlotControlsPathTests {

    @Test("RSMViewSelector.swift offers every RSM view")
    func rsmViewSelectorOffersAllViews() throws {
        #expect(try loadWorkbenchSource("RSMViewSelector.swift").contains("RSMView.allCases"))
    }

    // INV-RSM-PL-4: Default Z label for "Detector" column normalizes to publication standard
    @Test("publicationZLabel maps Detector to Intensity (counts)")
    func rsmPublicationZLabelNormalizesDetector() {
        #expect(RSMWorkspaceStore.publicationZLabel(for: "Detector") == "Intensity (counts)",
                "Generic 'Detector' column must normalize to 'Intensity (counts)' for publication use")
        #expect(RSMWorkspaceStore.publicationZLabel(for: "detector") == "Intensity (counts)",
                "Case-insensitive match: 'detector' must also normalize")
        #expect(RSMWorkspaceStore.publicationZLabel(for: "") == "Intensity (counts)",
                "Empty column name must also produce publication default")
    }

    // INV-RSM-PL-5: Custom column names are preserved
    @Test("publicationZLabel preserves custom non-standard column names")
    func rsmPublicationZLabelPreservesCustomNames() {
        #expect(RSMWorkspaceStore.publicationZLabel(for: "Intensity") == "Intensity",
                "Non-generic column name 'Intensity' must pass through unchanged")
        #expect(RSMWorkspaceStore.publicationZLabel(for: "κ (W/m·K)") == "κ (W/m·K)",
                "Custom column name must be preserved as-is")
    }

    // INV-RSM-PL-5b: renderedZLabel returns label exactly as provided (no auto-prefix)
    @Test("HeatmapRenderer.renderedZLabel returns label unchanged in all modes")
    func rsmLogModeZLabelNoPrefix() {
        #expect(HeatmapRenderer.renderedZLabel("Intensity (counts)", mode: .linear) == "Intensity (counts)",
                "Linear mode must return label unchanged")
        #expect(HeatmapRenderer.renderedZLabel("Intensity (counts)", mode: .log10) == "Intensity (counts)",
                "Log10 mode must not auto-prefix the Z/colorbar label")
        #expect(HeatmapRenderer.renderedZLabel("My Custom", mode: .log10) == "My Custom",
                "Log10 mode must not add any prefix to custom labels")
        let userLog = HeatmapRenderer.renderedZLabel("log10 Intensity (counts)", mode: .log10)
        #expect(userLog == "log10 Intensity (counts)",
                "User-supplied prefix must be preserved exactly as entered")
    }

    // INV-RSM-PL-7: Large font sizes produce sufficient left padding to avoid y-axis overlap
    @Test("HeatmapPlotLayout large fonts produce non-overlapping y-axis geometry")
    func rsmLargeFontsYAxisNoOverlap() {
        var style = WorkbenchChartStyle()
        style.titleFontSize = 28
        style.axisTitleFontSize = 24
        style.tickLabelFontSize = 22

        // Fractional RSM-style y-values produce wide tick labels (e.g. "-0.125", "0.625")
        // that stress-test the text-measurement-based layout expansion at large font sizes.
        // Integer-only values like [0, 1] produce labels too narrow to trigger expansion.
        let grid = HeatmapGrid(
            xValues: [0.0, 0.5, 1.0],
            yValues: [-0.125, 0.250, 0.625, 1.000],
            zMatrix: [
                [0.0, 0.5, 1.0],
                [0.5, 1.0, 1.5],
                [1.0, 1.5, 2.0],
                [1.5, 2.0, 2.5]
            ]
        )
        let payload = HeatmapPlotPayload(
            workflowID: "rsm", title: "Large font test",
            xLabel: "H (r.l.u.)", yLabel: "L (r.l.u.)", zLabel: "Intensity (counts)",
            grid: grid
        )
        let layout = HeatmapPlotLayout.compute(payload: payload, chartStyle: style)

        let paddingLeft = layout.gridRect.minX

        // Wide tick labels at 22pt must force paddingLeft beyond the 80pt base minimum.
        #expect(paddingLeft > 80,
                "At tick=22pt with fractional labels like \"-0.125\", paddingLeft must expand beyond the 80pt base")

        // Y-axis title right edge must not reach into the tick label lane.
        // Tick labels occupy [paddingLeft - tickToPlotGap(8) - labelWidth .. paddingLeft - 8].
        let titleRightEdge = layout.yLabelCenter.x + style.axisTitleFontSize / 2
        let tickLabelTrailingX = paddingLeft - 8  // tickToPlotGap
        #expect(titleRightEdge < tickLabelTrailingX,
                "Y-axis title right edge must not extend into the tick label lane")
    }

    // INV-RSM-PL-8: Fixed-H data recommends KL view
    @Test("CanonicalRSMDataset recommends KL view for fixed-H data")
    func rsmFixedHRecommendsKL() throws {
        let rsmTextFixedH = """
H     K     L     Detector
0.0   0.0   1.0   10.0
0.0   0.5   1.0   20.0
0.0   0.0   2.0   30.0
0.0   0.5   2.0   40.0
"""
        let dataset = try RSMDataParser.parse(text: rsmTextFixedH, title: "KL scan")
        #expect(dataset.recommendedView == .kl,
                "When H is fixed, recommended view must be KL")
        #expect(dataset.isViewCompatible(.kl),
                "KL view must be compatible when H is fixed")
        #expect(!dataset.isViewCompatible(.hl),
                "HL view must be incompatible when H is fixed — H doesn't vary")
        #expect(!dataset.isViewCompatible(.hk),
                "HK view must be incompatible when H is fixed")
    }

    // INV-RSM-PL-8b: Fixed-K data recommends HL view
    @Test("CanonicalRSMDataset recommends HL view for fixed-K data")
    func rsmFixedKRecommendsHL() throws {
        let rsmTextFixedK = """
H     K     L     Detector
-1.0  0.0   1.0   100.0
 0.0  0.0   1.0   200.0
 1.0  0.0   1.0   150.0
-1.0  0.0   1.5   110.0
 0.0  0.0   1.5   250.0
 1.0  0.0   1.5   180.0
"""
        let dataset = try RSMDataParser.parse(text: rsmTextFixedK, title: "HL scan")
        #expect(dataset.recommendedView == .hl,
                "When K is fixed, recommended view must be HL")
        #expect(dataset.isViewCompatible(.hl))
        #expect(!dataset.isViewCompatible(.kl))
        #expect(!dataset.isViewCompatible(.hk))
    }

    // INV-RSM-PL-9: View picker shows warning icon for incompatible view
    @Test("RSMViewSelector.swift shows warning icon when view is incompatible with data")
    func rsmShowsViewCompatibilityWarning() throws {
        let source = try loadWorkbenchSource("RSMViewSelector.swift")
        #expect(source.contains("isViewCompatible"),
                "View picker must check isViewCompatible to show compatibility warning")
        #expect(source.contains("exclamationmark.triangle") || source.contains("exclamationmark"),
                "View picker must show a warning symbol when the selected view is incompatible")
    }
}
