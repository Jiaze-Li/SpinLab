import SwiftUI

/// AFM workflow workspace — left column (search, actions and data selection).
struct AFMWorkspaceView: View {
    @AppContext private var appState: any WorkbenchAppContext

    var body: some View {
        let store = appState.workbench.afmWorkspace

        WorkflowWorkspaceLeftColumn(
            workflowID: store.workflowID,
            store: store,
            workbench: appState.workbench,
            searchExtra: { EmptyView() },
            leftExtra: { EmptyView() },
            actionBarTrailing: { EmptyView() }
        )
    }
}
