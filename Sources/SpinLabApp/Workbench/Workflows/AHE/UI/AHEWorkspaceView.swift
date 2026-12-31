import SwiftUI
import AppKit

/// AHE workflow workspace — left column (search, actions and data selection).
struct AHEWorkspaceView: View {
    @AppContext private var appState: any WorkbenchAppContext

    var body: some View {
        let ahe = appState.workbench.aheWorkspace

        WorkflowWorkspaceLeftColumn(
            workflowID: ahe.workflowID,
            store: ahe,
            workbench: appState.workbench,
            searchExtra: { EmptyView() },
            leftExtra: { AHEResultAssignmentSection(store: ahe) },
            actionBarTrailing: { EmptyView() }
        )
        .onAppear {
            print("[PERF][workbench] workspaceAppear name=AHE")
        }
    }
}
