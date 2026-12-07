import SwiftUI

// MARK: - Stable tab identity

/// A workflow tab the Workbench can remember across a restart. The workflow declares only the
/// stable ID of each tab; when and how it is saved is decided here and by the Workbench snapshot.
protocol WorkbenchPersistableTab: Hashable {
    var persistedTabID: String { get }
    static func tab(persistedID: String) -> Self?
}

extension WorkbenchPersistableTab where Self: RawRepresentable, RawValue == String {
    var persistedTabID: String { rawValue }
    static func tab(persistedID: String) -> Self? { Self(rawValue: persistedID) }
}

extension IVWorkbenchTab: WorkbenchPersistableTab {}
extension XYRotationWorkbenchTab: WorkbenchPersistableTab {}

/// 3ω raw values are display labels, so it persists the same stable keys its packs use.
extension ThreeOmegaWorkbenchTab: WorkbenchPersistableTab {
    var persistedTabID: String { packStableKey }
    static func tab(persistedID: String) -> ThreeOmegaWorkbenchTab? {
        tab(forStableKey: persistedID, includeLegacyAliases: true)
    }
}

extension TabRenderManager where Tab: WorkbenchPersistableTab {
    var persistedActiveTabID: String { activeTab.persistedTabID }

    /// A missing or unknown ID keeps the current (default) tab.
    func restoreActiveTab(persistedID: String?) {
        guard let persistedID, let tab = Tab.tab(persistedID: persistedID) else { return }
        activeTab = tab
    }
}

// MARK: - Tab selection

/// The one tab-change entry for multi-tab workflows: re-render the new tab and request a
/// (collapsed) interaction snapshot save.
struct WorkbenchWorkflowTabPicker<Tab: WorkbenchPersistableTab & Identifiable & Sendable>: View {
    @Environment(SpinLabAppState.self) private var appState

    @Bindable var manager: TabRenderManager<Tab>
    let tabs: [Tab]
    let tabLabel: (Tab) -> String
    let rerender: () -> Void

    var body: some View {
        WorkbenchPlotTabPicker(
            activeTab: $manager.activeTab,
            tabs: tabs,
            tabLabel: tabLabel,
            onChange: { _, _ in
                rerender()
                appState.scheduleInteractionSnapshotFlush(source: "workbenchTabSwitch")
            }
        )
    }
}
