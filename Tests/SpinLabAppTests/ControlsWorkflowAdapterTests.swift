import Foundation
import SwiftUI
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Behaviour of the workflow adapters behind the shared Controls Surface (spec 06 CS-28):
/// what each Common/Plot control writes into the real store and whether it schedules an
/// interaction-snapshot flush. These replace the old source-text checks of the per-workflow
/// views, which asserted how the legacy assemblers were wired rather than what they do.
@MainActor
@Suite("Controls adapters — state and persistence policy (real stores)", .rulesGlobalState)
struct ControlsWorkflowAdapterTests {
    private func descriptor(_ kind: WorkbenchWorkflowKind, _ appState: SpinLabAppState) -> WorkbenchControlsDescriptor {
        kind.controlsDescriptor(appState: appState, globalPlotDefaults: .constant([:]))
    }

    /// A schedule request sets the pending flag synchronously and clears it on the next turn.
    private func settle(_ appState: SpinLabAppState) async {
        for _ in 0..<5 where appState.isInteractionSnapshotFlushPending { await Task.yield() }
        appState.isInteractionSnapshotFlushPending = false
    }

    private func exercise<Store: WorkbenchStandardPlotWorkspaceStore>(
        _ store: Store, kind: WorkbenchWorkflowKind, appState: SpinLabAppState
    ) async {
        let name = "\(kind)"
        let d = descriptor(kind, appState)
        guard case .cartesianXY(let plot) = d.plot else { Issue.record("\(name) must be cartesianXY"); return }
        await settle(appState)

        // Persisted style change: flushed.
        plot.onChange()
        #expect(appState.isInteractionSnapshotFlushPending, "\(name) onChange flushes")
        await settle(appState)

        // Bindings reach the store.
        plot.minGapFraction.wrappedValue = 0.25
        plot.seriesRenderMode.wrappedValue = .scatter
        #expect(store.minGapFraction == 0.25, "\(name) gap")
        #expect(store.seriesRenderMode == .scatter, "\(name) render mode")
        plot.chartStyleOverrides.wrappedValue = ["tickTargetX": "7"]
        #expect(store.chartStyleOverrides["tickTargetX"] == "7", "\(name) chart style overrides")
        await settle(appState)

        // Transient per-tab render state: written to the store, NEVER flushed.
        plot.onXLabelOverride("X!")
        plot.onYLabelOverride("Y!")
        #expect(store.tabs.activeState.xLabelOverride == "X!", "\(name) x label")
        #expect(store.tabs.activeState.yLabelOverride == "Y!", "\(name) y label")
        plot.onAxisBoundUpdate(.xMin, 1)
        plot.onAxisBoundUpdate(.yMax, 9)
        #expect(store.tabs.activeState.axisRangeOverride?.xMin == 1, "\(name) x min")
        #expect(store.tabs.activeState.axisRangeOverride?.yMax == 9, "\(name) y max")
        plot.onTickCountUpdate(.x, 8)
        #expect(store.tabs.activeState.tickOverride?.x == 8, "\(name) tick count")
        #expect(!appState.isInteractionSnapshotFlushPending, "\(name): transient edits must not flush the snapshot")

        // Reset clears every range override atomically, with no flush.
        plot.onResetRanges()
        #expect(store.tabs.activeState.axisRangeOverride == nil, "\(name) reset ranges")
        #expect(!appState.isInteractionSnapshotFlushPending, "\(name): reset must not flush the snapshot")
    }

    @Test("AHE, IV, RT, XY Rotation and 3ω (Cartesian tabs) share one adapter contract")
    func standardStoresShareOneContract() async {
        let appState = SpinLabAppState()
        let wb = appState.workbench
        await exercise(wb.aheWorkspace, kind: .ahe, appState: appState)
        await exercise(wb.ivWorkspace, kind: .iv, appState: appState)
        await exercise(wb.rtWorkspace, kind: .rt, appState: appState)
        await exercise(wb.xyRotationWorkspace, kind: .xyRotation, appState: appState)
        wb.threeOmegaWorkspace.tabs.activeTab = .fieldSweep1omega  // the tab is restored; pick a Cartesian one
        await exercise(wb.threeOmegaWorkspace, kind: .threeOmega, appState: appState)
    }

    @Test("3ω Temperature Dependence: range reset is atomic and transient; persisted edits flush")
    func threeOmegaDualAxisPolicy() async {
        let appState = SpinLabAppState()
        let store = appState.workbench.threeOmegaWorkspace
        store.tabs.activeTab = .temperatureDependence
        let d = descriptor(.threeOmega, appState)
        guard case .dualAxis(let plot) = d.plot else { Issue.record("TD must be dualAxis"); return }
        await settle(appState)

        store.temperatureDependenceDisplayState.axisRangeOverride = DualAxisAxisRangeOverrideFixture.some
        plot.onResetRanges()
        #expect(store.temperatureDependenceDisplayState.axisRangeOverride == nil)
        #expect(!appState.isInteractionSnapshotFlushPending, "range reset is transient")
        plot.onTransientChange()
        #expect(!appState.isInteractionSnapshotFlushPending)
        plot.onDisplayStateChange()
        #expect(appState.isInteractionSnapshotFlushPending, "typography / ticks are persisted")
        await settle(appState)
    }

    @Test("Stack offset and gap exist only in the Cartesian XY Plot section")
    func stackGapOnlyCartesian() {
        let appState = SpinLabAppState()
        let store = appState.workbench.threeOmegaWorkspace
        for tab in ThreeOmegaWorkbenchTab.allCases {
            store.tabs.activeTab = tab
            let host = ControlsSurfaceHost(width: 520) {
                WorkbenchControlsSurface(descriptor: self.descriptor(.threeOmega, appState))
            }
            let hasSpacing = host.probe.frames.keys.contains { $0.hasPrefix("controls.plot.spacing") }
            #expect(hasSpacing == (tab != .temperatureDependence), "\(tab)")
        }
    }

    // MARK: Saved Plot names (CS-9): the Workbench draws no title, but an old template or
    // manual title still names the Plot it saves.

    private func hit(sample: String = "PN31|b|STO|111", temperature: String? = nil) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: "/x.json", measurementFilePath: "/x", sourceFilePath: "/x", workflowID: "afm",
            workflowDisplayName: "AFM", workflowCanonicalID: "afm", batchID: "PN31", sampleKey: sample,
            sampleSubstrate: "STO111", conditions: temperature.map { ["temperature": $0] } ?? [:], channels: [], appliedAt: .distantPast)
    }

    @Test("Saved Plot name priority: manual title > template result > default; clearing never loses the template")
    func heatmapTitlePriority() {
        let tokens = HeatmapTitleResolution.tokens(tab: "AFM", hit: hit(), numeric: [:])
        var state = HeatmapTabRenderState()
        #expect(HeatmapTitleResolution.renderTitleOverride(for: state, tokens: tokens).isEmpty, "no template, no override → source default")

        state.titleTemplate = "#tab #sample"
        let templated = HeatmapTitleResolution.renderTitleOverride(for: state, tokens: tokens)
        #expect(templated.hasPrefix("AFM"))

        state.titleOverride = "Manual"
        #expect(HeatmapTitleResolution.renderTitleOverride(for: state, tokens: tokens) == "Manual")

        state.titleOverride = ""
        #expect(HeatmapTitleResolution.renderTitleOverride(for: state, tokens: tokens) == templated, "clearing the override restores the template")

        state.titleTemplate = "   "
        #expect(HeatmapTitleResolution.renderTitleOverride(for: state, tokens: tokens).isEmpty, "blank template → default")
        state.titleTemplate = "#nothingHere"
        #expect(HeatmapTitleResolution.renderTitleOverride(for: state, tokens: tokens).isEmpty, "a template that resolves to nothing → default")
    }

    @Test("Name tokens come only from what the data provides, through the shared resolver")
    func heatmapAvailableTokens() {
        #expect(HeatmapTitleResolution.tokens(tab: "RSM", hit: nil, numeric: [:]) == ["tab": "RSM"])
        let tokens = HeatmapTitleResolution.tokens(
            tab: "AFM", hit: hit(temperature: "300K"), numeric: ["能量": "5"])
        #expect(Set(tokens.keys) == ["tab", "sample", "测试温度", "能量"], "no invented variables")
        #expect(HeatmapTitleResolution.templateTitle("#tab #测试温度", tokens: tokens) == "AFM 300K")
    }

    @Test("No title controls anywhere; fonts follow the declared roles per Plot Mode")
    func typographyRolesPerMode() {
        let appState = SpinLabAppState()
        guard case .heatmap(let afm) = descriptor(.afm, appState).plot,
              case .heatmap(let rsm) = descriptor(.rsm, appState).plot else { Issue.record("heatmap"); return }
        #expect(afm.fontRoles.isEmpty && rsm.fontRoles == [.axis, .ticks])
        #expect(!PlotFontRole.allCases.map(\.styleKey).contains("titleFontSize"))
    }
}

private enum DualAxisAxisRangeOverrideFixture {
    static var some: DualAxisAxisRangeOverride? { DualAxisAxisRangeOverride(xMin: 1, xMax: 2) }
}

/// View wiring that behaviour tests cannot reach without UI automation: the adapter tests pass
/// constant bindings, so check the live bindings at the shell and registry boundaries.
@Suite("Controls adapters — workflow view wiring (source)")
struct ControlsWorkflowViewWiringTests {
    private func view(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: workbenchSourceURL("\(name).swift", projectRoot: root), encoding: .utf8)
    }

    @Test("The result area binds shared defaults for display and editing through every workflow adapter")
    func viewsBindGlobalPlotDefaults() throws {
        let area = try view("WorkflowWorkspaceResultArea")
        let calls = area.components(separatedBy: ".controlsDescriptor(").dropFirst()
        #expect(calls.count == 2)
        for call in calls {
            #expect(call.prefix { $0 != ")" }.contains("globalPlotDefaults: $bindableWorkbench.globalPlotDefaults"))
        }
        let registry = try view("WorkbenchControlsRegistry")
        for name in ["ahe", "iv", "rt", "xyRotation", "threeOmega", "rsm", "afm"] {
            #expect(registry.contains("case .\(name): return workbench.\(name)Workspace.controlsDescriptor(appState: appState, globalPlotDefaults: globalPlotDefaults)"))
        }
    }

    /// SwiftUI view wiring has no behaviour-test seam; capture/restore itself is covered by
    /// `WorkbenchActiveTabPersistenceTests`.
    @Test("Multi-tab workflow views select tabs through the shared remembering picker")
    func multiTabViewsUseSharedTabPicker() throws {
        for name in ["IV", "XYRotation", "ThreeOmega"] {
            let source = try view("\(name)WorkspaceView")
            #expect(source.contains("WorkbenchWorkflowTabPicker("), "\(name)")
            #expect(source.contains("manager: store.tabs"), "\(name)")
        }
    }
}
