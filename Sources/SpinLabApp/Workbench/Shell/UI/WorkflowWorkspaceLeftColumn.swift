import SwiftUI

/// The workflow workspace's left column: title, search/action bar, workflow-specific
/// extras, and the unified data pane tree. Workflow Specific controls are mounted in the
/// right-side A2 params bar above the plot (`WorkflowWorkspaceResultArea`) via
/// `WorkbenchControlsSurface` (spec 06 CS-1).
struct WorkflowWorkspaceLeftColumn<
    Store: WorkbenchWorkspaceProviding,
    SearchExtra: View,
    LeftExtra: View,
    ActionBarTrailing: View
>: View {

    let workflowID: String
    let store: Store
    let workbench: WorkbenchFeatureStore

    let searchExtra: SearchExtra
    let leftExtra: LeftExtra
    let actionBarTrailing: ActionBarTrailing

    init(
        workflowID: String,
        store: Store,
        workbench: WorkbenchFeatureStore,
        controls: WorkbenchControlsDescriptor,
        @ViewBuilder searchExtra: () -> SearchExtra,
        @ViewBuilder leftExtra: () -> LeftExtra,
        @ViewBuilder actionBarTrailing: () -> ActionBarTrailing
    ) {
        self.workflowID = workflowID
        self.store = store
        self.workbench = workbench
        _ = controls
        self.searchExtra = searchExtra()
        self.leftExtra = leftExtra()
        self.actionBarTrailing = actionBarTrailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: .zero) {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                titleBar
                WorkflowWorkspaceSearchSection(
                    workflowID: workflowID,
                    store: store,
                    workbench: workbench,
                    searchExtra: searchExtra,
                    actionBarTrailing: actionBarTrailing
                )
            }
            .padding(.horizontal, AppSpacing.lg)
            .padding(.bottom, AppSpacing.md)

            if !(leftExtra is EmptyView) {
                leftExtra
                    .padding(.horizontal, AppSpacing.lg)
                    .padding(.bottom, AppSpacing.md)
            }

            Divider()

            GeometryReader { proxy in
                HStack(alignment: .top, spacing: 0) {
                    WorkflowWorkspaceResultsList(
                        workflowID: workflowID,
                        store: store,
                        workbench: workbench
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Single-selection workflows (AFM, RSM) hold at most one file, which the results list
                    // already shows; the Selected tray is only useful when several can accumulate.
                    if workbench.selectionMode(for: workflowID) == .multiple,
                       workbench.basketSelectedCount(for: workflowID) > 0 {
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor))
                            .frame(width: SelectedHitsLayout.separatorWidth)

                        SelectedHitsTray(workflowID: workflowID, workbench: workbench)
                            .frame(width: SelectedHitsLayout.width(primaryWidth: proxy.size.width))
                            .frame(maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var titleBar: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(workbench.selectedWorkflowDefinition?.displayName ?? "Workflow")
                .font(AppFontScale.sectionTitle)
            Spacer()
        }
        .padding(.top, AppSpacing.xs)
    }
}
