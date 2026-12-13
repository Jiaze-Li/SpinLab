import SwiftUI

struct WorkflowWorkspaceActionBar<Store: WorkbenchWorkspaceProviding, ActionBarTrailing: View>: View {
    @AppContext private var appState: any WorkbenchAppContext

    let workflowID: String
    let store: Store
    let workbench: WorkbenchFeatureStore
    let actionBarTrailing: ActionBarTrailing

    var body: some View {
        let readiness = workbench.readinessProjection(for: workflowID, store: store)

        HStack(spacing: AppSpacing.md) {
            Button("Search") {
                workbench.runWorkflowMeasurementSearch(
                    workflowID: workflowID,
                    libraryRootPath: appState.library.librarySettings.rootPath,
                    librarySettings: appState.library.librarySettings
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(workbench.isSearchRunning(for: workflowID) || appState.library.librarySettings.rootPath == nil)
            .accessibilityIdentifier("workbench.searchButton")

            Button("Analyze") {
                store.runAnalysis(selectedHitsSnapshot: workbench.selectedHitsSnapshot(for: workflowID))
            }
            .buttonStyle(.bordered)
            .disabled(!readiness.hasSelectedData || store.isAnalyzing)
            .accessibilityIdentifier("workbench.analyzeButton")

            WorkbenchLoadPackPopover(workflowID: workflowID, store: store)

            Menu {
                if workbench.selectionMode(for: workflowID) == .multiple {
                    Button(workbench.isAllSelected(for: workflowID) ? "Deselect All" : "Select All") {
                        if workbench.isAllSelected(for: workflowID) {
                            workbench.deselectCurrentResults(for: workflowID)
                        } else {
                            workbench.selectAll(for: workflowID)
                        }
                    }
                    .disabled(!readiness.hasFoundData)
                    .accessibilityIdentifier("workbench.selectAll")
                }

                Button("Clear Selected") {
                    workbench.deselectAll(for: workflowID)
                }
                .disabled(workbench.basketSelectedCount(for: workflowID) == 0)
                .accessibilityIdentifier("workbench.clearSelected")
            } label: {
                Image(systemName: "ellipsis.circle")
                    .accessibilityLabel("More actions")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("workbench.moreMenu")

            if readiness.isRunning {
                ProgressView().controlSize(.small)
            }

            Spacer(minLength: AppSpacing.md)

            actionBarTrailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension WorkflowWorkspaceActionBar where ActionBarTrailing == EmptyView {
    init(workflowID: String, store: Store, workbench: WorkbenchFeatureStore) {
        self.workflowID = workflowID
        self.store = store
        self.workbench = workbench
        self.actionBarTrailing = EmptyView()
    }
}
