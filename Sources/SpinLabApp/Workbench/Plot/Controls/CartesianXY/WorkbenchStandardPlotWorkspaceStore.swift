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
    var activePdfData: Data? { tabs.activePdfData }
    var activeLayout: WorkbenchPlotLayout? { tabs.activeLayout }
    var activeChartManifestPayload: WorkbenchPlotPayload? { tabs.activeManifestPayload }
    var seriesLabelOverrides: [String: String] { tabs.activeSeriesLabelOverrides }

    var canReorderSeries: Bool { tabs.activeOutput.manifestPayload?.seriesReorderable ?? false }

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

    func togglePointLabelVisibility(sampleID: String, pointIndex: Int) {
        tabs.togglePointLabelVisibility(sampleID: sampleID, pointIndex: pointIndex)
        rerenderForStyleChange()
    }
}
