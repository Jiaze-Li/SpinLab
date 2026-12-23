import SwiftUI

/// The shared result area: result header, save bar, workflow-specific controls, figure pager and plot canvas.
struct WorkflowWorkspaceResultArea<Store: WorkbenchWorkspaceProviding>: View {
    @AppContext private var appState: any WorkbenchAppContext

    let workflowID: String
    let store: Store
    let workbench: WorkbenchFeatureStore

    var body: some View {
        let queryText = workbench.searchQueryText(for: workflowID)
        @Bindable var bindableWorkbench = workbench
        let plotStyleDescriptor = workbench.workflowKind(for: workflowID)?.controlsDescriptor(
            appState: appState,
            globalPlotDefaults: $bindableWorkbench.globalPlotDefaults
        )

        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            WorkbenchResultHeaderShell(
                store: store,
                analysisMessage: store.saveMessage ?? store.analysisMessage,
                warningCount: store.warningLog.count,
                isAnalyzing: store.isAnalyzing,
                hasAnalysisResult: store.hasAnalysisResult,
                hasActiveImageData: store.activeImageData != nil,
                hasActiveManifestPayload: store.activeChartManifestPayload != nil,
                usesFormalPlotSave: (store as? any FormalPlotSaving)?.usesFormalPlotSave(isV2Library: appState.isV2LibraryLayout) ?? false,
                plotStyleDescriptor: plotStyleDescriptor,
                onClearPlot: { store.clearPlot() },
                onSaveAnalysis: {
                    store.saveAnalysis(searchQueryText: queryText)
                },
                onSaveToLibrary: {
                    store.persistToLibrary {
                        appState.library.loadWorkbenchResultsForCurrentSelection()
                        appState.library.loadMeasurementDataForCurrentSelection()
                    }
                }
            )

            if let formal = store as? any FormalPlotSaving, formal.usesFormalPlotSave(isV2Library: appState.isV2LibraryLayout) {
                FormalPlotSaveBar(store: formal)
            }

            // `plotStyleInPopover: true` renders only `WorkbenchSpecificSection` inline here;
            // Common + Plot controls live inside `WorkbenchPlotStylePopoverButton` in the header.
            if let plotStyleDescriptor, !plotStyleDescriptor.specific.isEmpty {
                WorkbenchControlsSurface(descriptor: plotStyleDescriptor, plotStyleInPopover: true)
                    .accessibilityIdentifier("workbench.a2ParamsBar")
            }

            if let paging = store as? any WorkbenchFigurePaging {
                WorkbenchFigurePager(store: paging)
            }

            WorkbenchPlotCanvas(
                exportArtifacts: store.activeExportArtifacts,
                layout: store.activeLayout,
                legendDragGeometry: store.activeLegendDragGeometry,
                axisHitGeometry: store.activeAxisHitGeometry,
                onLegendDrag: { pt in
                    store.updateLegendPoint(pt)
                    appState.scheduleInteractionSnapshotFlush(source: "legendDrag")
                },
                onTogglePointLabelVisibility: { key, p in
                    store.togglePointLabelVisibility(sampleID: key, pointIndex: p)
                },
                axisEditSessionProvider: { target in
                    guard let kind = workbench.workflowKind(for: workflowID) else { return nil }
                    let descriptor = kind.controlsDescriptor(
                        appState: appState,
                        globalPlotDefaults: $bindableWorkbench.globalPlotDefaults
                    )
                    return descriptor.plot.axisEditSession(for: target)
                },
                seriesPayload: store.activeChartManifestPayload,
                relatedCharts: store.relatedCharts,
                libraryRootURL: store.libraryRootURL
            )
        }
    }
}
