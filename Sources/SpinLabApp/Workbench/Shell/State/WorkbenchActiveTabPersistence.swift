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

extension AHEWorkbenchTab: WorkbenchPersistableTab {}
extension IVWorkbenchTab: WorkbenchPersistableTab {}
extension XYRotationWorkbenchTab: WorkbenchPersistableTab {}

extension RTWorkbenchTab: WorkbenchPersistableTab {
    var persistedTabID: String { stableKey }
    static func tab(persistedID: String) -> RTWorkbenchTab? {
        allCases.first { $0.stableKey == persistedID || $0.rawValue == persistedID }
    }
}

/// 3ω raw values are display labels, so it persists the same stable keys its packs use.
extension ThreeOmegaWorkbenchTab: WorkbenchPersistableTab {
    var persistedTabID: String { packStableKey }
    static func tab(persistedID: String) -> ThreeOmegaWorkbenchTab? {
        tab(forStableKey: persistedID, includeLegacyAliases: true)
    }
}

@MainActor
protocol WorkbenchLegendPersisting: AnyObject {
    func capturedLegendPoints() -> [String: [Double]]
    func restoreLegendPoints(_ map: [String: [Double]])
}

extension TabRenderManager: WorkbenchLegendPersisting where Tab: WorkbenchPersistableTab {}

extension TabRenderManager where Tab: WorkbenchPersistableTab {
    var persistedActiveTabID: String { activeTab.persistedTabID }

    /// A missing or unknown ID keeps the current (default) tab.
    func restoreActiveTab(persistedID: String?) {
        guard let persistedID, let tab = Tab.tab(persistedID: persistedID) else { return }
        activeTab = tab
    }

    func capturedLegendPoints() -> [String: [Double]] {
        var result: [String: [Double]] = [:]
        for (tab, state) in tabStates {
            guard let lp = state.legendPoint, lp.x.isFinite, lp.y.isFinite else { continue }
            result[tab.persistedTabID] = [lp.x, lp.y]
        }
        return result
    }

    func restoreLegendPoints(_ map: [String: [Double]]) {
        for tab in tabStates.keys {
            tabStates[tab]?.legendPoint = nil
        }
        for (key, arr) in map {
            guard arr.count == 2, arr[0].isFinite, arr[1].isFinite else { continue }
            guard let tab = Tab.tab(persistedID: key) else { continue }
            tabStates[tab, default: TabRenderState()].legendPoint = CGPointCodable(CGPoint(x: arr[0], y: arr[1]))
        }
    }
}

// MARK: - Tab selection

/// The one tab-change entry for multi-tab workflows: re-render the new tab and request a
/// (collapsed) interaction snapshot save.
struct WorkbenchWorkflowTabPicker<Tab: WorkbenchPersistableTab & Identifiable & Sendable>: View {
    @AppContext private var appState: any WorkbenchAppContext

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
