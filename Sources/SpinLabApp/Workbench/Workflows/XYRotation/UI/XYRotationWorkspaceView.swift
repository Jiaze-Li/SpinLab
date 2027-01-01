import SwiftUI

/// XY Rotation workflow workspace — left column (search, actions and data selection).
struct XYRotationWorkspaceView: View {
    @AppContext private var appState: any WorkbenchAppContext

    var body: some View {
        let store = appState.workbench.xyRotationWorkspace

        WorkflowWorkspaceLeftColumn(
            workflowID: store.workflowID,
            store: store,
            workbench: appState.workbench,
            searchExtra: { EmptyView() },
            leftExtra: { EmptyView() },
            actionBarTrailing: {
                XYRotationActionBarTabPicker()
                    .environment(\.appContext, appState)
            }
        )
        .onAppear {
            print("[PERF][workbench] workspaceAppear name=XYRotation")
        }
    }
}

// MARK: - Action-bar tab picker

/// Tab picker only — rendered in the workflow action bar's trailing slot, after Load.
/// Stack offset / gap belong to the shared Cartesian XY Plot section.
private struct XYRotationActionBarTabPicker: View {
    @AppContext private var appState: any WorkbenchAppContext

    var body: some View {
        let store = appState.workbench.xyRotationWorkspace

        WorkbenchWorkflowTabPicker(
            manager: store.tabs,
            tabs: XYRotationWorkbenchTab.allCases,
            tabLabel: { $0.displayName },
            rerender: { store.rerenderForStyleChange() }
        )
    }
}
