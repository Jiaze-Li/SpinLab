import SwiftUI
import SpinLabDomain

/// Heatmap workflows (AFM, RSM) share one state shape for the controls Surface: the `heatmap`
/// Plot section reads the same display state and calls the same update methods. The workflow
/// supplies only its axes, font roles and Specific content (CS-15, CS-28).
@MainActor
protocol WorkbenchHeatmapControlsStore: WorkbenchWorkspaceProviding {
    var heatmapDisplayState: HeatmapTabRenderState { get }
    /// The hit that was actually analyzed; title tokens bind to it (never to the search list).
    var analyzedHit: WorkflowMeasurementSearchHit? { get }
    var cachedSampleNumericDisplay: [String: [String: String]] { get }
    /// Numeric title values frozen when the hit was analyzed; nil only for legacy restored packs.
    var analyzedNumericDisplay: [String: String]? { get }
    /// Value of the `#tab` template token ("AFM" / "RSM").
    var heatmapTitleTabToken: String { get }
    func updateHeatmapColorScaleMode(_ mode: HeatmapColorScaleMode)
    func updateHeatmapInterpolationMode(_ mode: HeatmapInterpolationMode)
    func updateHeatmapShowColorbar(_ isShown: Bool)
    func updateHeatmapZDomainState(_ state: HeatmapZDomainState)
}

extension RSMWorkspaceStore: WorkbenchHeatmapControlsStore {
    var heatmapTitleTabToken: String { "RSM" }
}
extension AFMWorkspaceStore: WorkbenchHeatmapControlsStore {
    var heatmapTitleTabToken: String { "AFM" }
}

extension WorkbenchHeatmapControlsStore {
    func heatmapControlsDescriptor(
        appState: any WorkbenchAppContext,
        globalPlotDefaults: Binding<[String: String]>,
        flushSource: String,
        axes: PlotAxesModel,
        fontRoles: [PlotFontRole],
        specific: WorkbenchSpecificContent
    ) -> WorkbenchControlsDescriptor {
        let state = heatmapDisplayState
        let styleChange: () -> Void = {
            // Font sizes / transparent background write into the shared plot defaults,
            // a snapshot field — legitimately flushed.
            self.rerenderForStyleChange()
            appState.scheduleInteractionSnapshotFlush(source: flushSource)
        }
        let common = WorkbenchCommonControlsModel(globalPlotDefaults: globalPlotDefaults, onStyleChange: styleChange)
        let plot = HeatmapControlsModel(
            colorScaleMode: state.colorScaleMode,
            interpolationMode: state.interpolationMode,
            zDomainState: state.zDomainState,
            showColorbar: state.showColorbar,
            globalPlotDefaults: globalPlotDefaults,
            fontRoles: fontRoles,
            axes: axes,
            onStyleChange: styleChange,
            onColorScaleModeChange: { self.updateHeatmapColorScaleMode($0) },
            onInterpolationModeChange: { self.updateHeatmapInterpolationMode($0) },
            onZDomainStateChange: { self.updateHeatmapZDomainState($0) },
            onShowColorbarChange: { self.updateHeatmapShowColorbar($0) }
        )
        return WorkbenchControlsDescriptor(common: common, plot: .heatmap(plot), specific: specific)
    }
}
