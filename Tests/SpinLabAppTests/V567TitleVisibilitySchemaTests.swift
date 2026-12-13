import Foundation
import Testing
@testable import SpinLabApp

// MARK: - Title Visibility schema + persistence audit (Phase 1: schema/persistence only)
//
// Covers showTitle: Bool = true across the three plot-family typed display
// states — TabRenderState (Cartesian XY), DualAxisDisplayState/Snapshot,
// HeatmapTabRenderState — and their pack round-trip / legacy-JSON compatibility.
// No renderer/layout/UI behavior is exercised here.

@Suite("Title visibility schema (Gate showTitle Phase 1)")
struct V567TitleVisibilitySchemaTests {

    // MARK: - Defaults and persisted round-trip (all three families)

    @Test("showTitle defaults: new XY and Heatmap states draw no title (specs/06 CS-9); DualAxis defaults to true and its Workbench render path forces it off")
    func showTitleDefaults() {
        #expect(!TabRenderState().showTitle)
        #expect(DualAxisDisplayState().showTitle)
        #expect(DualAxisDisplayStateSnapshot().showTitle)
        #expect(DualAxisDisplayStateSnapshot.default.showTitle)
        #expect(!HeatmapTabRenderState().showTitle)
    }

    @Test("showTitle = false survives encode/decode for every persisted display-state type")
    func showTitleFalseRoundTrips() throws {
        let xy = try JSONDecoder().decode(
            TabRenderState.self, from: JSONEncoder().encode(TabRenderState(showTitle: false)))
        let dual = try JSONDecoder().decode(
            DualAxisDisplayStateSnapshot.self,
            from: JSONEncoder().encode(DualAxisDisplayStateSnapshot(showTitle: false)))
        let heatmap = try JSONDecoder().decode(
            HeatmapTabRenderState.self, from: JSONEncoder().encode(HeatmapTabRenderState(showTitle: false)))
        #expect(!xy.showTitle)
        #expect(!dual.showTitle)
        #expect(!heatmap.showTitle)
    }

    // MARK: - Cartesian XY: TabRenderState

    @Test("XY: old pack JSON missing showTitle decodes to true")
    func xyLegacyJSONMissingFieldDefaultsToTrue() throws {
        let json = """
        {
          "titleOverride": "T",
          "xLabelOverride": "X",
          "yLabelOverride": "Y"
        }
        """
        let decoded = try JSONDecoder().decode(TabRenderState.self, from: Data(json.utf8))
        #expect(decoded.showTitle, "showTitle missing in old pack must default to true")
    }

    @Test("XY: an old Plot's title is drawn only when the Plot is redrawn as saved; restored into the Workbench it is hidden")
    @MainActor
    func xyOldTitleKeptOnlyForSavedRedraw() throws {
        let old = try JSONDecoder().decode(TabRenderState.self, from: Data(#"{"titleOverride": "Saved"}"#.utf8))
        let redraw = TabRenderManager<AHEWorkbenchTab>(defaultTab: .ahe)
        redraw.restoreStates([AHEWorkbenchTab.ahe.rawValue: old], keepTitles: true) { AHEWorkbenchTab(rawValue: $0) }
        #expect(redraw.displayStateSnapshot(for: .ahe).showTitle, "a stored Plot redraws with the title it was saved with")
        let workbench = TabRenderManager<AHEWorkbenchTab>(defaultTab: .ahe)
        workbench.restoreStates([AHEWorkbenchTab.ahe.rawValue: old]) { AHEWorkbenchTab(rawValue: $0) }
        #expect(!workbench.displayStateSnapshot(for: .ahe).showTitle, "the Workbench draws no title (specs/06 CS-9)")
        #expect(workbench.state(for: .ahe).titleOverride == "Saved", "the saved name is kept")
    }

    @Test("XY: reopening a saved formal Plot for editing preserves showTitle and titleOverride across AHE, RT, and 3ω")
    @MainActor
    func prepareToOpenFormalPlotKeepsSavedShowTitle() {
        func manifest(workflowID: String, methodID: String) -> XYCurvesPlotCodec.Manifest {
            XYCurvesPlotCodec.Manifest(
                schemaVersion: 1,
                format: XYCurvesPlotCodec.format,
                title: "Saved",
                resolvedTitle: "Saved",
                savedAt: Date(timeIntervalSince1970: 0),
                appVersion: "test",
                workflowID: workflowID,
                workflowLabel: workflowID,
                xAxisLabel: "X",
                yAxisLabel: "Y",
                channelSummary: "ch",
                inputs: [],
                sampleUIDs: [],
                curves: [],
                science: .init(methodID: methodID, fieldUnit: nil, minGapFraction: 0.15),
                display: TabRenderState(titleOverride: "Saved", showTitle: true),
                showPlotGrid: true,
                legendAnchor: "",
                chartStyleOverrides: [:],
                globalPlotDefaults: [:],
                curvesSHA256: "",
                curvesByteLength: 0
            )
        }
        let target = FormalPlotReplaceTarget(plotID: "plot-1", expectedRevision: 1, expectedInputs: [])

        let ahe = AHEWorkspaceStore(workflowID: "ahe")
        ahe.prepareToOpenFormalPlot(manifest: manifest(workflowID: "ahe", methodID: "ahe_ordinary_hall_linear_v1"), target: target, libraryRootPath: "/tmp")
        #expect(ahe.tabs.state(for: .ahe).showTitle)
        #expect(ahe.tabs.state(for: .ahe).titleOverride == "Saved")

        let rt = RTWorkspaceStore(workflowID: "rt")
        rt.prepareToOpenFormalPlot(manifest: manifest(workflowID: "rt", methodID: "rt_linear_rxx_vs_temperature_v1"), target: target, libraryRootPath: "/tmp")
        #expect(rt.tabs.state(for: .rtCurve).showTitle)
        #expect(rt.tabs.state(for: .rtCurve).titleOverride == "Saved")

        let threeOmega = ThreeOmegaWorkspaceStore(workflowID: "3w")
        threeOmega.prepareToOpenFormalPlot(manifest: manifest(workflowID: "3w", methodID: "3w_field_sweep_1omega_v1"), target: target, libraryRootPath: "/tmp")
        #expect(threeOmega.tabs.state(for: .fieldSweep1omega).showTitle)
        #expect(threeOmega.tabs.state(for: .fieldSweep1omega).titleOverride == "Saved")
    }

    @Test("XY: WorkbenchTabDisplayStateSnapshot carries showTitle")
    func xySnapshotCarriesShowTitle() {
        let snapshot = WorkbenchTabDisplayStateSnapshot(
            titleOverride: "",
            xLabelOverride: "",
            yLabelOverride: "",
            seriesLabelOverrides: [:],
            legendPoint: nil,
            hiddenPointLabelsBySeries: [:],
            seriesOrder: nil,
            axisRangeOverride: nil,
            showPointTags: false,
            showTitle: false
        )
        #expect(!snapshot.showTitle)
        // `with(...)` copies must preserve showTitle unchanged.
        #expect(!snapshot.with(seriesOrder: ["a"]).showTitle)
        #expect(!snapshot.with(hiddenSeriesKeys: ["a"]).showTitle)
    }

    @Test("XY: TabRenderManager.displayStateSnapshot threads showTitle from tabStates")
    @MainActor
    func xyManagerThreadsShowTitle() {
        let manager = TabRenderManager<AHEWorkbenchTab>(defaultTab: .ahe)
        manager.tabStates[.ahe] = TabRenderState(showTitle: false)
        #expect(!manager.displayStateSnapshot(for: .ahe).showTitle)
    }

    // MARK: - DualAxis: DualAxisDisplayState / DualAxisDisplayStateSnapshot

    @Test("DualAxis: snapshot() and init(_:) round-trip showTitle between mutable state and snapshot")
    func dualAxisStateSnapshotConversionPreservesShowTitle() {
        var state = DualAxisDisplayState()
        state.showTitle = false
        let snapshot = state.snapshot()
        #expect(!snapshot.showTitle, "snapshot() must carry showTitle from mutable state")

        let roundTrippedState = DualAxisDisplayState(snapshot)
        #expect(!roundTrippedState.showTitle, "init(_:) from snapshot must carry showTitle back")
    }

    @Test("DualAxis: old pack JSON missing showTitle decodes to true")
    func dualAxisLegacyJSONMissingFieldDefaultsToTrue() throws {
        let json = """
        {
          "titleOverride": "",
          "xLabelOverride": "",
          "leftYLabelOverride": "",
          "rightYLabelOverride": "",
          "leftSeriesStyle": {"linePattern": "solid", "markerShape": "square", "markerFill": "open"},
          "rightSeriesStyle": {"linePattern": "dashed", "markerShape": "circle", "markerFill": "filled"},
          "axisColorPolicy": "templatePaired"
        }
        """
        let decoded = try JSONDecoder().decode(DualAxisDisplayStateSnapshot.self, from: Data(json.utf8))
        #expect(decoded.showTitle, "showTitle missing in old DualAxis pack must default to true")
    }

    @Test("DualAxis: showTitle survives ThreeOmegaPackConfig round-trip via temperatureDependenceDisplayState")
    func dualAxisSurvivesThreeOmegaPackConfigRoundTrip() throws {
        let config = ThreeOmegaPackConfig(
            device: "dev", geometry: ThreeOmegaGeometry(), fitRanges: [],
            v3Method: "auto", rahe1Method: "auto", rahe3Method: "auto", rtFilePath: nil,
            sampleBatchAndSubstrate: "", activeTab: "raw", titleTemplate: "",
            minGapFraction: 0.15, showPlotGrid: true,
            plotLegendAnchor: "",
            temperatureDependenceDisplayState: DualAxisDisplayStateSnapshot(showTitle: false)
        )
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ThreeOmegaPackConfig.self, from: data)
        #expect(decoded.temperatureDependenceDisplayState?.showTitle == false,
                "showTitle = false must survive ThreeOmegaPackConfig encode → decode")
    }

    // MARK: - Heatmap: HeatmapTabRenderState

    @Test("Heatmap: old pack JSON missing showTitle decodes to true")
    func heatmapLegacyJSONMissingFieldDefaultsToTrue() throws {
        let json = """
        {
          "schemaVersion": 1,
          "titleOverride": "",
          "xLabelOverride": "",
          "yLabelOverride": "",
          "zLabelOverride": "",
          "showColorbar": true,
          "colorScaleMode": "linear",
          "colormapKey": "viridis",
          "zDomainState": {"mode": "auto", "percentilePreset": "p1_99", "manualRange": {"minText": "", "maxText": ""}}
        }
        """
        let decoded = try JSONDecoder().decode(HeatmapTabRenderState.self, from: Data(json.utf8))
        #expect(decoded.showTitle, "showTitle missing in old heatmap pack must default to true")
        #expect(decoded.schemaVersion == 1, "adding showTitle must not force-migrate schemaVersion on decode")
    }

    @Test("Heatmap: showTitle survives RSMPackConfig round-trip")
    func heatmapSurvivesRSMPackConfigRoundTrip() throws {
        let config = RSMPackConfig(
            packState: RSMPackState(
                sourceFileIdentity: "/tmp/rsm-title.dat",
                detectorColumnName: "Detector",
                activeView: .hl
            ),
            displayState: HeatmapTabRenderState(showTitle: false)
        )
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(RSMPackConfig.self, from: data)
        #expect(!decoded.displayState.showTitle,
                "showTitle = false must survive RSMPackConfig encode → decode")
    }
}
