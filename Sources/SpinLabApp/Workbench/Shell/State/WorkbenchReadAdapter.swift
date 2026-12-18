import Foundation

/// Read-only snapshot of a workflow store's shell-facing result surface.
///
/// Example:
/// `let read = WorkbenchReadAdapter(store: appState.workbench.xyRotationWorkspace)`
/// `let payload = read.activePayload`
@MainActor
struct WorkbenchReadAdapter<IngestionResult: Sendable, TabKey: Hashable & Sendable> {
    let ingestionResult: IngestionResult?
    let activePayload: WorkbenchPlotPayload?
    let activeImageData: Data?
    let activeLayout: WorkbenchPlotLayout?
    let tabOutputs: [TabKey: TabRenderOutput]

    init(
        ingestionResult: IngestionResult?,
        activePayload: WorkbenchPlotPayload?,
        activeImageData: Data?,
        activeLayout: WorkbenchPlotLayout?,
        tabOutputs: [TabKey: TabRenderOutput]
    ) {
        self.ingestionResult = ingestionResult
        self.activePayload = activePayload
        self.activeImageData = activeImageData
        self.activeLayout = activeLayout
        self.tabOutputs = tabOutputs
    }
}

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

extension WorkbenchReadAdapter {
    init(store: AHEWorkspaceStore) where IngestionResult == AHEIngestionResult, TabKey == AHEWorkbenchTab {
        self.init(
            ingestionResult: store.ingestionResult,
            activePayload: store.tabs.activeManifestPayload,
            activeImageData: store.tabs.activeImageData,
            activeLayout: store.tabs.activeLayout,
            tabOutputs: store.tabs.tabOutputs
        )
    }

    init(store: XYRotationWorkspaceStore) where IngestionResult == XYRotationIngestionResult, TabKey == XYRotationWorkbenchTab {
        self.init(
            ingestionResult: store.ingestionResult,
            activePayload: store.tabs.activeManifestPayload,
            activeImageData: store.tabs.activeImageData,
            activeLayout: store.tabs.activeLayout,
            tabOutputs: store.tabs.tabOutputs
        )
    }

    init(store: ThreeOmegaWorkspaceStore) where IngestionResult == ThreeOmegaIngestionResult, TabKey == ThreeOmegaWorkbenchTab {
        self.init(
            ingestionResult: store.ingestionResult,
            activePayload: store.tabs.activeManifestPayload,
            activeImageData: store.tabs.activeImageData,
            activeLayout: store.tabs.activeLayout,
            tabOutputs: store.tabs.tabOutputs
        )
    }
}
