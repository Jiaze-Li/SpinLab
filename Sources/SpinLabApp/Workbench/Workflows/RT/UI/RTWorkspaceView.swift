import SwiftUI

/// RT workflow workspace — left column (search/action bar/controls/results).
/// RT has no Specific controls, so the Surface renders only Common and Plot.
struct RTWorkspaceView: View {
    @AppContext private var appState: any WorkbenchAppContext

    var body: some View {
        let store = appState.workbench.rtWorkspace
        @Bindable var workbench = appState.workbench

        WorkflowWorkspaceLeftColumn(
            workflowID: store.workflowID,
            store: store,
            workbench: appState.workbench,
            controls: store.controlsDescriptor(
                appState: appState,
                globalPlotDefaults: $workbench.globalPlotDefaults
            ),
            searchExtra: { EmptyView() },
            leftExtra: { EmptyView() },
            actionBarTrailing: { EmptyView() }
        )
        .onAppear {
            print("[PERF][workbench] workspaceAppear name=RT")
        }
    }
}

extension RTWorkspaceStore {
    /// RT has no Specific controls, so the Surface renders only Common and Plot.
    @MainActor
    func controlsDescriptor(
        appState: any WorkbenchAppContext,
        globalPlotDefaults: Binding<[String: String]>
    ) -> WorkbenchControlsDescriptor {
        standardControlsDescriptor(
            appState: appState,
            globalPlotDefaults: globalPlotDefaults,
            flushSource: "rtStyleChange",
            canReorderSeries: canReorderSeries,
            currentSeriesOrder: activeSeriesOrder,
            axisUnits: [
                axisUnitModel(role: .x, quantity: .temperature),
                axisUnitModel(role: .y, quantity: .rxx),
            ]
        )
    }

    func updateDisplayUnit(_ candidate: String, for quantity: WorkbenchPhysicalQuantity) -> String? {
        switch displayUnitSettings.update(candidate, for: quantity) {
        case .failure(let error):
            return error.message
        case .success(false):
            return nil
        case .success(true):
            rerenderForStyleChange()
            return nil
        }
    }

    @MainActor
    private func axisUnitModel(role: PlotAxisRole, quantity: WorkbenchPhysicalQuantity) -> PlotAxisUnitModel {
        PlotAxisUnitModel(
            role: role,
            currentUnit: displayUnitSettings.unit(for: quantity),
            onCommit: { candidate in
                self.updateDisplayUnit(candidate, for: quantity)
            }
        )
    }
}
