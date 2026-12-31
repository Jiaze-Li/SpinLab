import SwiftUI

/// The four stacked-curve workspaces share the controls adapter and series ordering.
@MainActor
protocol WorkbenchStandardPlotWorkspaceStore: WorkbenchWorkspaceProviding, WorkbenchTabRenderedPlotStore {
    var minGapFraction: Double { get set }
}

extension WorkbenchStandardPlotWorkspaceStore {
    var activeSeriesOrder: [String]? { tabs.activeState.seriesOrder }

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

/// Builds the shared Controls Surface descriptor for the four stacked-curve workflows
/// (AHE, IV, RT, XY Rotation). The workflow reads its store here and passes plain values and
/// closures to the Surface; the shared UI never touches the store (CS-28, AC4).
///
/// Per-workflow differences stay as explicit parameters: the snapshot-flush label used for
/// diagnostics, the series-reorder state (AHE always allows reordering
/// regardless of the manifest flag), and the Specific content.
extension WorkbenchStandardPlotWorkspaceStore {
    @MainActor
    func standardControlsDescriptor(
        appState: any WorkbenchAppContext,
        globalPlotDefaults: Binding<[String: String]>,
        flushSource: String,
        canReorderSeries: Bool,
        currentSeriesOrder: [String]?,
        axisUnits: [PlotAxisUnitModel] = [],
        specific: WorkbenchSpecificContent = .empty
    ) -> WorkbenchControlsDescriptor {
        // Persisted style change: re-render and flush the interaction snapshot.
        let onChange: () -> Void = {
            self.rerenderForStyleChange()
            appState.scheduleInteractionSnapshotFlush(source: flushSource)
        }
        // Per-tab render state (series order/visibility/rename, label overrides, ranges,
        // ticks) is not a snapshot field: re-render only.
        let onTransientChange: () -> Void = { self.rerenderForStyleChange() }
        let state = tabs.activeState
        let layout = tabs.activeLayout
        let sourceToken = tabs.activeSourceIdentityKey

        let common = WorkbenchCommonControlsModel(globalPlotDefaults: globalPlotDefaults, onStyleChange: onChange)

        let plot = CartesianXYControlsModel(
            minGapFraction: Binding(get: { self.minGapFraction }, set: { self.minGapFraction = $0 }),
            seriesRenderMode: Binding(get: { self.seriesRenderMode }, set: { self.seriesRenderMode = $0 }),
            globalPlotDefaults: globalPlotDefaults,
            chartStyleOverrides: Binding(get: { self.chartStyleOverrides }, set: { self.chartStyleOverrides = $0 }),
            series: CartesianXYSeriesControls(
                payload: activeChartManifestPayload,
                controlModel: tabs.activeOutput.seriesControlModel,
                currentOrder: currentSeriesOrder,
                hiddenKeys: state.hiddenSeriesKeys,
                labelOverrides: seriesLabelOverrides,
                canReorder: canReorderSeries,
                onOrderCommit: { self.updateSeriesOrder($0) },
                onVisibilityChange: { self.updateSeriesVisibility(identityKey: $0, isVisible: $1) },
                onRenameLabel: { self.updateSeriesLabel(identityKey: $0, newLabel: $1) }
            ),
            xLabelOverride: state.xLabelOverride,
            yLabelOverride: state.yLabelOverride,
            renderedXLabel: layout?.xAxisLabel ?? "",
            renderedYLabel: layout?.yAxisLabel ?? "",
            sourceResetToken: sourceToken,
            onXLabelOverride: { self.updateXAxisLabel($0) },
            onYLabelOverride: { self.updateYAxisLabel($0) },
            axisUnits: axisUnits,
            activeLayout: layout,
            axisRangeOverride: state.axisRangeOverride,
            onAxisBoundUpdate: { self.updateAxisBound($0, value: $1) },
            onResetRanges: { self.resetAxisRanges() },
            onResetAxisRange: { self.resetAxisRange(for: $0) },
            tickOverride: state.tickOverride,
            onTickCountUpdate: { self.updateTickCount(axis: $0, count: $1) },
            onChange: onChange,
            onTransientChange: onTransientChange
        )

        return WorkbenchControlsDescriptor(common: common, plot: .cartesianXY(plot), specific: specific)
    }
}
