import CoreGraphics
import Foundation

/// A Cartesian XY workflow store whose plot state lives in a `TabRenderManager` — AHE, IV, RT,
/// XY Rotation and 3ω. The active tab outputs, plot style edits (axis labels, legend position, series labels
/// and visibility, axis ranges, tick counts) and the shared display settings are the same for all
/// of them, so they are written once here as default implementations (rule 1b in
/// `docs/architecture/INDEX.md`; `scripts/check_duplicate_implementations.py` keeps new copies
/// out). A store that needs something extra keeps its own method — 3ω's `updateLegendPoint`
/// also clears the legend anchor shared by its tabs, and its `updateSeriesOrder` (not part of
/// this protocol) normalizes order keys shared by its two field-sweep tabs.
@MainActor
protocol WorkbenchTabRenderedPlotStore: WorkbenchCartesianXYPlottingStore {
    associatedtype PlotTab: Hashable & Sendable

    var tabs: TabRenderManager<PlotTab> { get }

    func rerenderForStyleChange()
    func resetAxisRanges()
    func updateAxisBound(_ bound: AxisRangeBound, value: Double?)
    func resetAxisRange(for axis: PlotTickAxis)
    func updateTickCount(axis: PlotTickAxis, count: Int)
}

extension WorkbenchTabRenderedPlotStore {
    var activeImageData: Data? { tabs.activeImageData }
    var activeChartPNG: Data? { activeImageData }
    var activePdfData: Data? { tabs.activePdfData }
    var activeLayout: WorkbenchPlotLayout? { tabs.activeLayout }
    var activeChartManifestPayload: WorkbenchPlotPayload? { tabs.activeManifestPayload }
    var seriesLabelOverrides: [String: String] { tabs.activeSeriesLabelOverrides }

    var seriesRenderMode: SeriesRenderMode {
        get { tabs.seriesRenderMode }
        set { tabs.seriesRenderMode = newValue }
    }

    var chartStyleOverrides: [String: String] {
        get { tabs.chartStyleOverrides }
        set { tabs.chartStyleOverrides = newValue }
    }

    func updateLegendPoint(_ point: CGPoint) {
        tabs.updateLegendPoint(point)
        rerenderForStyleChange()
    }

    func updateXAxisLabel(_ label: String) {
        tabs.updateXLabelOverride(label)
        rerenderForStyleChange()
    }

    func updateYAxisLabel(_ label: String) {
        tabs.updateYLabelOverride(label)
        rerenderForStyleChange()
    }

    func updateSeriesLabel(identityKey: String, newLabel: String) {
        tabs.updateSeriesLabel(identityKey: identityKey, newLabel: newLabel)
    }

    func updateSeriesVisibility(identityKey: String, isVisible: Bool) {
        tabs.updateSeriesVisibility(identityKey: identityKey, isVisible: isVisible)
    }

    func updateAxisBound(_ bound: AxisRangeBound, value: Double?) {
        guard tabs.updateAxisBound(bound, value: value) else { return }
        rerenderForStyleChange()
    }

    /// Atomically clears all four axis-range bounds for the active tab.
    func resetAxisRanges() {
        guard tabs.resetAxisRangeOverride() else { return }
        rerenderForStyleChange()
    }

    /// Atomically clears both bounds of a single axis (X or Y) for the active tab.
    func resetAxisRange(for axis: PlotTickAxis) {
        guard tabs.resetAxisRangeOverride(for: axis) else { return }
        rerenderForStyleChange()
    }

    func updateTickCount(axis: PlotTickAxis, count: Int) {
        guard tabs.updateTickCount(axis: axis, count: count) else { return }
        rerenderForStyleChange()
    }
}

/// Marks a workflow store as a full participant in the standard (stacked-curve) Cartesian
/// XY plot controls surface — the shape shared by AHE, IV, RT, and XY Rotation.
///
/// Conforming stores expose everything `WorkbenchStandardPlotControls` needs to derive its
/// ~25 value/binding inputs from `store` alone, via the `init(store:...)` overload in
/// `WorkbenchStandardPlotControls+StoreDriven.swift`. Two fields — `canReorderSeries` and
/// the current series order — are deliberately NOT derived here and stay explicit call-site
/// parameters: AHE has no `activeSeriesOrder` or `canReorderSeries` of its own (its concrete
/// reordering state lives only in `tabs.activeState.seriesOrder`), so folding those two
/// through this protocol would silently disable AHE's series drag-reorder. RSM and 3ω are
/// intentionally excluded — see `docs/architecture/workbench/modules/PLOT_SYSTEM.md`; 3ω shares
/// the tab outputs and style edits above through `WorkbenchTabRenderedPlotStore`.
@MainActor
protocol WorkbenchStandardPlotWorkspaceStore: WorkbenchWorkspaceProviding, WorkbenchTabRenderedPlotStore
where PlotTab: CaseIterable & Identifiable, PlotTab.AllCases: RandomAccessCollection {
    var minGapFraction: Double { get set }
}

extension WorkbenchStandardPlotWorkspaceStore {
    /// The active tab's drag-reorder order; an empty order goes back to the default order.
    func updateSeriesOrder(_ order: [String]) {
        tabs.updateSeriesOrder(order)
    }
}

extension AHEWorkspaceStore: WorkbenchStandardPlotWorkspaceStore {}
extension IVWorkspaceStore: WorkbenchStandardPlotWorkspaceStore {}
extension RTWorkspaceStore: WorkbenchStandardPlotWorkspaceStore {}
extension XYRotationWorkspaceStore: WorkbenchStandardPlotWorkspaceStore {}
extension ThreeOmegaWorkspaceStore: WorkbenchTabRenderedPlotStore {}
