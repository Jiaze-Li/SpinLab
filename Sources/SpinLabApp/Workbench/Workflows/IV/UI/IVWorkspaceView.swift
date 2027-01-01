import SwiftUI

/// IV workflow workspace — left column (search, actions and data selection).
struct IVWorkspaceView: View {
    @AppContext private var appState: any WorkbenchAppContext

    var body: some View {
        let store = appState.workbench.ivWorkspace

        WorkflowWorkspaceLeftColumn(
            workflowID: store.workflowID,
            store: store,
            workbench: appState.workbench,
            searchExtra: { EmptyView() },
            leftExtra: { EmptyView() },
            actionBarTrailing: {
                IVActionBarTabPicker()
                    .environment(\.appContext, appState)
            }
        )
        .onAppear {
            print("[PERF][workbench] workspaceAppear name=IV")
        }
    }
}

// MARK: - Action-bar tab picker

/// Tab picker only — rendered in the workflow action bar's trailing slot, after Load.
/// Stack offset / gap belong to the shared Cartesian XY Plot section.
private struct IVActionBarTabPicker: View {
    @AppContext private var appState: any WorkbenchAppContext

    var body: some View {
        let store = appState.workbench.ivWorkspace

        WorkbenchWorkflowTabPicker(
            manager: store.tabs,
            tabs: IVWorkbenchTab.allCases,
            tabLabel: { $0.displayName },
            rerender: { store.rerenderForStyleChange() }
        )
    }
}
