import AppKit
import Observation
import SwiftUI

struct RootSplitView: View {
    @Environment(SpinLabAppState.self) private var appState
    @State private var expandedSidebarNodeIDs: Set<String> = []
    @State private var sidebarMenuProvider = SpinLabSidebarMenuProvider()
    // Held here (not per-area) so `AppPrimaryContent`/`AppDetailContent` read
    // the same live instances in both the Primary and Detail panes of the
    // single app-wide `AppWorkspaceShell`.
    @State private var inboxViewModel = InboxViewModel()
    @State private var libraryState = LibraryWorkspaceState()
    private let sidebarTopInset: CGFloat = 64
    private let appRouter = AppRouter()

    var body: some View {
        @Bindable var bindableAppState = appState
        @Bindable var bindableGate = appState.libraryFeatureStore.conditionConversionGate

        AppWorkspaceShell {
            VStack(spacing: 0) {
                Color.clear
                    .frame(height: sidebarTopInset)

                ScrollView(.vertical) {
                    SidebarTreeView(
                        nodes: sidebarMenuProvider.makeMenu(appState: appState, selectedArea: appState.selectedArea),
                        expandedNodeIDs: expandedSidebarNodeIDs,
                        selectedNodeIDs: selectedSidebarNodeIDs,
                        onNodeTap: handleSidebarNodeTap,
                        contextMenuItems: contextMenuItems(for:)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        } primary: {
            VStack(spacing: 0) {
                if appState.libraryFeatureStore.isLibraryReadOnly {
                    LibraryReadOnlyBanner()
                }
                AppPrimaryContent(inboxViewModel: inboxViewModel, libraryState: libraryState)
            }
        } detail: {
            AppDetailContent(libraryState: libraryState)
        }
        // Stable Library lifecycle owner: observers + global dialogs/sheets live
        // here, above the shell, so they survive any Primary/Detail route change.
        .modifier(LibraryWorkspaceHost(state: libraryState))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            appState.publish.autoPublishEnabled = true
            WebPublishHoldNotifier.requestPermission()
            appState.loadExistingDrawers()
            appState.pickUpPhoneSamples(manual: false)
            libraryState.start(appState: appState)
            restoreSidebarInteractionState()
            pruneExpandedSidebarStateForSelectedArea()
            // Not persisted here: restoreSidebarInteractionState() just loaded this exact
            // state from disk, so writing it back immediately would be a no-op save.
        }
        .task {
            // Collect phone submissions every 30 seconds while the window is in front; about every 2 minutes otherwise.
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                tick += 1
                if NSApp.isActive || tick % 4 == 0 {
                    appState.pickUpPhoneSamples(manual: false)
                }
            }
        }
        .task {
            let publishStore = appState.publish
            let worker = Task.detached(priority: .utility) {
                await ResearchTopicSaveQueue.runLoop(
                    filling: ThreeOmegaResearchEvidence.Filling(),
                    shouldKeepLocal: { draft, libraryRoot in
                        let webRepo = LibrarySettingsStore().load().webLibraryRepoPath
                        return PublishFeatureStore.shouldKeepResearchSaveLocal(
                            draft: draft,
                            libraryRoot: libraryRoot,
                            webRepoPath: webRepo
                        )
                    },
                    onSaved: { result, draft, libraryRoot in
                    let webRepo = LibrarySettingsStore().load().webLibraryRepoPath
                    let outcome = PublishFeatureStore.recordResearchSaveForSync(
                        result: result,
                        draft: draft,
                        libraryRoot: libraryRoot,
                        webRepoPath: webRepo
                    )
                    result.syncState = outcome.syncState.rawValue
                    result.syncHoldReason = outcome.syncHoldReason?.rawValue
                    if let note = outcome.syncNote {
                        result.syncNote = note
                    }
                    if outcome.record?.syncState == .syncPending, let topicID = result.topicID {
                        Task { @MainActor in
                            publishStore.syncResearchTopic(topicID: topicID, libraryRoot: libraryRoot)
                        }
                    }
                })
            }
            await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appState.pickUpPhoneSamples(manual: false)
        }
        .onChange(of: appState.selectedArea) { _, _ in
            pruneExpandedSidebarStateForSelectedArea()
            persistSidebarInteractionState()
        }
        .alert(item: $bindableAppState.activeAlert) { alertState in
            Alert(
                title: Text(alertState.title),
                message: Text(alertState.message),
                dismissButton: .default(Text("OK")) {
                    appState.clearActiveAlert()
                }
            )
        }
        .sheet(item: $bindableGate.pendingPlan) { plan in
            SidecarConditionConversionSheet(
                plan: plan,
                isRunning: appState.libraryFeatureStore.conditionConversionGate.isRunning,
                onConfirm: {
                    appState.libraryFeatureStore.conditionConversionGate.confirm(
                        onError: { appState.libraryFeatureStore.libraryDrawerError = $0 },
                        onComplete: { appState.loadExistingDrawers() }
                    )
                },
                onDecline: { appState.libraryFeatureStore.conditionConversionGate.pendingPlan = nil }
            )
        }
    }

    private var selectedSidebarNodeIDs: Set<String> {
        var selected: Set<String> = []
        switch appState.selectedArea {
        case .workbench:
            switch appState.workbench.currentRoute {
            case .measurements:
                selected.insert(SidebarMenuNodeID.area(.workbench))
            case .workflow(let id):
                selected.insert(SidebarMenuNodeID.workbenchWorkflow(id))
            }
        case .library:
            selected.formUnion(SidebarMenuNodeID.selectedLibraryNodeIDs(for: appState.library.currentRoute))
        case .inbox:
            selected.insert(SidebarMenuNodeID.area(.inbox))
        case .publish:
            selected.insert(SidebarMenuNodeID.area(.publish))
        }
        return selected
    }

    private func restoreSidebarInteractionState() {
        expandedSidebarNodeIDs = Self.restoredSidebarExpandedNodeIDs(from: appState.interactionValue(\.sidebar))
    }

    /// Restore persisted expansion verbatim; do not force Workflows open on every launch.
    /// Legacy snapshots still use their older Library/prefix expansion fields.
    static func restoredSidebarExpandedNodeIDs(from state: SidebarInteractionState) -> Set<String> {
        if !state.expandedNodeIDs.isEmpty {
            return state.expandedNodeIDs
        }
        var ids: Set<String> = []
        if state.isLibraryTreeExpanded {
            ids.insert(SidebarMenuNodeID.area(.library))
        }
        for prefix in state.expandedPrefixes {
            ids.insert(SidebarMenuNodeID.libraryPrefix(prefix))
        }
        if ids.isEmpty {
            ids.insert(SidebarMenuNodeID.area(.inbox))
        }
        return ids
    }

    /// No-op: all chevron states are preserved across area switches.
    /// Each chevron only responds to direct user interaction.
    private func pruneExpandedSidebarStateForSelectedArea() {}

    private func persistSidebarInteractionState() {
        let isLibraryTreeExpanded = expandedSidebarNodeIDs.contains(SidebarMenuNodeID.area(.library))
        let expandedPrefixes: Set<String> = Set<String>(expandedSidebarNodeIDs.compactMap { nodeID in
            guard nodeID.hasPrefix("library-prefix:") else {
                return nil
            }
            return String(nodeID.dropFirst("library-prefix:".count))
        })

        appState.updateInteractionValue(
            \.sidebar,
            to: SidebarInteractionState(
                isLibraryTreeExpanded: isLibraryTreeExpanded,
                expandedPrefixes: expandedPrefixes,
                expandedNodeIDs: expandedSidebarNodeIDs
            ),
            source: "sidebarInteraction"
        )
    }

    private func handleSidebarNodeTap(_ node: SidebarMenuNode) {
        if case .libraryPrefix = node.kind {
            toggleSidebarNodeExpansion(node.id)
            return
        }
        if case .libraryWorkflowsGroup = node.kind {
            toggleSidebarNodeExpansion(node.id)
            return
        }

        guard let path = appRouter.routePath(for: node.kind) else {
            return
        }

        if case .area = node.kind {
            toggleSidebarNodeExpansion(node.id)
            appState.navigate(to: path)
            return
        }

        appState.navigate(to: path)
    }

    private func toggleSidebarNodeExpansion(_ nodeID: String) {
        if expandedSidebarNodeIDs.contains(nodeID) {
            expandedSidebarNodeIDs.remove(nodeID)
        } else {
            expandedSidebarNodeIDs.insert(nodeID)
        }
        persistSidebarInteractionState()
    }

    private func contextMenuItems(for node: SidebarMenuNode) -> [SidebarContextMenuItem] {
        guard case let .libraryBatch(prefix, batchID, _) = node.kind else {
            return []
        }

        return [
            SidebarContextMenuItem(
                id: "delete:\(prefix):\(batchID)",
                title: "Delete Drawer…",
                role: .destructive
            ) {
                // Deletion is closed for now: this reports "删除功能暂未开放" and touches no file.
                appState.library.deleteExistingDrawer(batchId: batchID)
            }
        ]
    }

    private func presentAuditTrailExportPanel() {
        let panel = NSSavePanel()
        panel.title = "Export Audit Trail"
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "spinlab_audit_trail.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() != .OK {
            return
        }
        guard let destinationURL = panel.url else {
            return
        }

        do {
            let summary = try appState.exportAuditTrail(to: destinationURL)
            appState.presentAlert(
                title: "Audit Trail Exported",
                message: "Saved \(summary.entryCount) log entries to \(destinationURL.path)."
            )
        } catch {
            appState.presentAlert(
                title: "Export Failed",
                message: error.localizedDescription
            )
        }
    }
}
