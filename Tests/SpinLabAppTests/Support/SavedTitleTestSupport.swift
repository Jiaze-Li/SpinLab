@testable import SpinLabApp

/// Old data only: a tab or Heatmap state that carries a title the user once typed. The Workbench no longer
/// edits or draws titles (specs/06 CS-9), but Plots saved before keep them and must still read back.
@MainActor
extension TabRenderManager {
    func setSavedTitleOverride(_ title: String) {
        tabStates[activeTab, default: TabRenderState()].titleOverride = title
    }
}

@MainActor
extension WorkbenchStandardPlotWorkspaceStore {
    func setSavedPlotTitle(_ title: String) {
        tabs.setSavedTitleOverride(title)
        rerenderForStyleChange()
    }
}

@MainActor
extension AFMWorkspaceStore {
    func setSavedHeatmapTitle(_ title: String) {
        guard heatmapDisplayState.titleOverride != title else { return }
        heatmapDisplayState.titleOverride = title
        rerenderForStyleChange()
    }
}
