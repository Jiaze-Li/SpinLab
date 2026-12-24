import Foundation

// MARK: - TabRenderManager point tag interface

extension TabRenderManager {

    /// Toggles visibility of a single point label on the active tab.
    /// Key is sampleID (preferred) or legacy Int-string fallback.
    func togglePointLabelVisibility(sampleID: String, pointIndex: Int) {
        tabStates[activeTab, default: TabRenderState()].pointTags.toggleVisibility(
            sampleID: sampleID, pointIndex: pointIndex
        )
    }
}
