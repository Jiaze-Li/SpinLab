import Foundation

// MARK: - WorkbenchReadinessProjection

/// Derived board-level readiness projection for the active Workbench workflow.
///
/// This is a read-only projection of module-owned state, not stored lifecycle state.
/// `WorkflowWorkspaceActionBar` reads it for Select All, Analyze and progress gating.
struct WorkbenchReadinessProjection: Sendable, Hashable {
    let searchResultCount: Int
    let selectedCount: Int
    let isRunning: Bool

    init(searchResultCount: Int, selectedCount: Int, isRunning: Bool) {
        self.searchResultCount = max(0, searchResultCount)
        self.selectedCount = max(0, selectedCount)
        self.isRunning = isRunning
    }

    var hasFoundData: Bool { searchResultCount > 0 }
    var hasSelectedData: Bool { selectedCount > 0 }
}

extension WorkbenchReadinessProjection {
    @MainActor
    init<Store: WorkbenchWorkspaceProviding>(
        workbench: WorkbenchFeatureStore,
        workflowID: String,
        store: Store
    ) {
        self.init(
            searchResultCount: workbench.searchResultsList(for: workflowID).count,
            selectedCount: workbench.basketSelectedCount(for: workflowID),
            isRunning: workbench.isSearchRunning(for: workflowID) || store.isAnalyzing
        )
    }
}

extension WorkbenchFeatureStore {
    @MainActor
    func readinessProjection<Store: WorkbenchWorkspaceProviding>(
        for workflowID: String,
        store: Store
    ) -> WorkbenchReadinessProjection {
        WorkbenchReadinessProjection(workbench: self, workflowID: workflowID, store: store)
    }
}
