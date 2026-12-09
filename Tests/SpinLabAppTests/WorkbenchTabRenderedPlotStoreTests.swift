import CoreGraphics
import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// The plot style edits are written once, as `WorkbenchTabRenderedPlotStore` defaults (rule 1b,
/// issue #337). These tests call them the way the canvas and controls do — through the protocol
/// existentials — so a store that silently fell back to `WorkbenchPlottingStore`'s empty defaults
/// would fail here.
@MainActor
@Suite("Workbench tab-rendered plot style defaults")
struct WorkbenchTabRenderedPlotStoreTests {

    private func assertStyleEdits<S: WorkbenchTabRenderedPlotStore>(_ store: S) {
        let plotting: any WorkbenchPlottingStore = store
        plotting.updatePlotTitle("Title")
        plotting.updateXAxisLabel("X label")
        plotting.updateYAxisLabel("Y label")
        plotting.updateLegendPoint(CGPoint(x: 0.25, y: 0.75))
        plotting.updateSeriesLabel(identityKey: "series-a", newLabel: "Renamed")
        plotting.updateSeriesVisibility(identityKey: "series-a", isVisible: false)

        let state = store.tabs.activeState
        #expect(state.titleOverride == "Title")
        #expect(state.xLabelOverride == "X label")
        #expect(state.yLabelOverride == "Y label")
        #expect(state.legendPoint.map { CGPoint(x: $0.x, y: $0.y) } == CGPoint(x: 0.25, y: 0.75))
        #expect(state.seriesLabelOverrides["series-a"] == "Renamed")
        #expect(state.hiddenSeriesKeys.contains("series-a"))

        let xy: any WorkbenchCartesianXYPlottingStore = store
        xy.showPlotGrid = !store.tabs.showPlotGrid
        #expect(store.tabs.showPlotGrid == xy.showPlotGrid)
        xy.chartStyleOverrides = ["k": "v"]
        #expect(store.tabs.chartStyleOverrides == ["k": "v"])

        store.updateAxisBound(.xMin, value: 1.5)
        store.updateTickCount(axis: .x, count: 7)
        #expect(store.tabs.activeState.axisRangeOverride?.xMin == 1.5)
        #expect(store.tabs.activeState.tickOverride?.x == PlotTickConfiguration.clamp(7))
        store.resetAxisRanges()
        #expect(store.tabs.activeState.axisRangeOverride?.xMin == nil)
    }

    @Test func aheUsesSharedStyleEdits() {
        assertStyleEdits(AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue))
    }

    @Test func ivUsesSharedStyleEdits() {
        assertStyleEdits(IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue))
    }

    @Test func rtUsesSharedStyleEdits() {
        assertStyleEdits(RTWorkspaceStore(workflowID: WorkflowKey.rt.rawValue))
    }

    @Test func xyRotationUsesSharedStyleEdits() {
        assertStyleEdits(XYRotationWorkspaceStore(workflowID: WorkflowKey.xyRotation.rawValue))
    }

    @Test func threeOmegaUsesSharedStyleEdits() {
        assertStyleEdits(ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue))
    }

    /// 3ω keeps its own legend edit: it also clears the legend anchor shared by its tabs.
    @Test func threeOmegaLegendDragClearsAnchor() {
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.tabs.legendAnchor = "top-left"
        (store as any WorkbenchPlottingStore).updateLegendPoint(CGPoint(x: 0.5, y: 0.5))
        #expect(store.tabs.legendAnchor.isEmpty)
    }

    /// The shared series-order edit stores a drag order and treats an empty order as "default".
    @Test func standardStoresShareSeriesOrder() {
        let store = RTWorkspaceStore(workflowID: WorkflowKey.rt.rawValue)
        let workspace: any WorkbenchWorkspaceProviding = store
        workspace.updateSeriesOrder(["b", "a"])
        #expect(store.tabs.activeState.seriesOrder == ["b", "a"])
        workspace.updateSeriesOrder([])
        #expect(store.tabs.activeState.seriesOrder == nil)
    }
}
