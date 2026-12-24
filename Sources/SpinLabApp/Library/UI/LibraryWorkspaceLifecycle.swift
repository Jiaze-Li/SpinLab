import SwiftUI

// MARK: - Stable Library lifecycle owner
//
// Everything below used to run from `LibraryPrimaryView` (onAppear/onChange/
// onDisappear), which meant it only ran while the legacy Library page was the
// mounted Primary view — and re-ran on every remount (e.g. Gallery → Samples).
// `LibraryWorkspaceState` is owned by `RootSplitView`, which never unmounts, so
// the lifecycle is hosted here and driven by `LibraryWorkspaceHost`.

extension LibraryWorkspaceState {

    /// One-time initialisation. Idempotent: route switches never call this again.
    func start(appState: any LibraryAppContext) {
        viewModel.bindActions(from: appState)
        guard !hasStarted else {
            return
        }
        markStarted()
        applyRestoredInteractionState(appState: appState)
        syncDrawerSelection(appState: appState)
        if appState.selectedArea == .library {
            didEnterLibraryArea(appState: appState)
        }
    }

    /// Work that used to happen each time the Library page appeared. Now keyed
    /// to entering the Library *area* (not any one route's view).
    func didEnterLibraryArea(appState: any LibraryAppContext) {
        viewModel.validateLibraryCacheOnAppear()
        // onChange(of: selectedSampleId) does not fire for a value that was
        // already set (restored/initial selection), so load explicitly.
        appState.library.loadWorkbenchResultsForCurrentSelection()
        appState.library.loadMeasurementDataForCurrentSelection()
        appState.library.refreshRecomputeStaleCount()
    }

    // MARK: Selection reconciliation

    func syncDrawerSelection(appState: any LibraryAppContext) {
        let lib = appState.library
        let output = LibrarySelectionSync.syncDrawerSelection(
            input: .init(
                selectedPrefix: lib.librarySelectedPrefix,
                selectedBatchId: lib.librarySelectedBatchId,
                selectedSampleId: lib.librarySelectedSampleId
            ),
            existingGroupsByPrefix: lib.libraryExistingGroups
        )
        lib.librarySelectedPrefix = output.selectedPrefix
        lib.librarySelectedBatchId = output.selectedBatchId
        lib.librarySelectedSampleId = output.selectedSampleId
    }

    // MARK: Interaction state (restore + persist; schema unchanged)

    func interactionSnapshot(appState: any LibraryAppContext) -> LibraryInteractionState {
        let lib = appState.library
        return LibraryInteractionState(
            selectedPrefix: lib.librarySelectedPrefix,
            selectedBatchId: lib.librarySelectedBatchId,
            selectedSampleId: lib.librarySelectedSampleId,
            isLibrarySettingsExpanded: isLibrarySettingsExpanded,
            isSearchWorkspaceExpanded: isSearchWorkspaceExpanded,
            isMetadataSectionExpanded: isMetadataSectionExpanded,
            searchBatchIdText: searchBatchIdText,
            searchSubstrateText: searchSubstrateText,
            searchKeywordText: searchKeywordText,
            searchOxygenText: searchOxygenText,
            searchTemperatureText: searchTemperatureText,
            searchEnergyText: searchEnergyText,
            searchOxygenToleranceText: searchOxygenToleranceText,
            searchTemperatureToleranceText: searchTemperatureToleranceText,
            searchEnergyToleranceText: searchEnergyToleranceText,
            searchHasExecuted: searchHasExecuted,
            expandedWorkflowIDs: expandedWorkflows.isEmpty ? nil : expandedWorkflows,
            expandedSetIDs: expandedSets.isEmpty ? nil : expandedSets,
            expandedUncategorizedIDs: expandedUncategorized.isEmpty ? nil : expandedUncategorized
        )
    }

    func applyRestoredInteractionState(appState: any LibraryAppContext) {
        let restored = viewModel.restoredInteractionState()
        let lib = appState.library
        lib.librarySelectedPrefix = restored.selectedPrefix
        lib.librarySelectedBatchId = restored.selectedBatchId
        lib.librarySelectedSampleId = restored.selectedSampleId
        isLibrarySettingsExpanded = restored.isLibrarySettingsExpanded
        isSearchWorkspaceExpanded = restored.isSearchWorkspaceExpanded
        isMetadataSectionExpanded = restored.isMetadataSectionExpanded
        searchBatchIdText = restored.searchBatchIdText
        searchSubstrateText = restored.searchSubstrateText
        searchKeywordText = restored.searchKeywordText
        searchOxygenText = restored.searchOxygenText
        searchTemperatureText = restored.searchTemperatureText
        searchEnergyText = restored.searchEnergyText
        searchOxygenToleranceText = restored.searchOxygenToleranceText
        searchTemperatureToleranceText = restored.searchTemperatureToleranceText
        searchEnergyToleranceText = restored.searchEnergyToleranceText
        expandedWorkflows = restored.expandedWorkflowIDs ?? []
        expandedSets = restored.expandedSetIDs ?? []
        expandedUncategorized = restored.expandedUncategorizedIDs ?? []
        // Search *results* are page-local; the Search page re-executes when it
        // mounts with `searchHasExecuted` restored.
        searchHasExecuted = restored.searchHasExecuted
    }

    func scheduleInteractionStatePersist(appState: any LibraryAppContext, immediate: Bool = false) {
        interactionPersistTask?.cancel()
        interactionPersistTask = Task { @MainActor [weak appState, weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 160_000_000)
                guard !Task.isCancelled else {
                    return
                }
            }
            guard let self, let appState else {
                return
            }
            self.viewModel.persistInteractionState(self.interactionSnapshot(appState: appState))
        }
    }

    func flushInteractionState(appState: any LibraryAppContext) {
        interactionPersistTask?.cancel()
        interactionPersistTask = nil
        viewModel.persistInteractionState(interactionSnapshot(appState: appState))
    }
}

// MARK: - Host modifier (root-level observation + global dialogs/sheets)

/// Applied once at `RootSplitView` level, above `AppWorkspaceShell`. Hosts every
/// Library observer and every dialog/sheet that must survive a route change.
/// No Library Primary/Detail view presents a global dialog or sheet itself.
struct LibraryWorkspaceHost: ViewModifier {
    @AppContext private var appState: any LibraryAppContext
    @Bindable var state: LibraryWorkspaceState

    func body(content: Content) -> some View {
        content
            .modifier(LibraryWorkspaceObservers(state: state))
            .modifier(LibraryDialogsModifier(
                pendingSelectionChangeDialogBinding: Binding(
                    get: { appState.library.hasPendingSelectionChange() },
                    set: { isPresented in
                        if !isPresented {
                            appState.library.cancelPendingSelectionChange()
                        }
                    }
                ),
                pendingPrompt: appState.library.libraryPendingSelectionChangePrompt,
                onSaveAndSwitch: { state.viewModel.saveAndContinuePendingSelectionChange() },
                onDiscardAndSwitch: { state.viewModel.discardAndContinuePendingSelectionChange() },
                onCancelSwitch: { appState.library.cancelPendingSelectionChange() },
                isShowingSampleChangeLog: $state.isShowingSampleChangeLog,
                selectedSample: state.selectedExistingSample(appState),
                changeLog: state.selectedExistingSample(appState).map { appState.library.sampleChangeLog(for: $0) } ?? ([], nil)
            ))
            .alert(
                "Unable to Switch Sample",
                isPresented: Binding(
                    get: { appState.library.libraryNavigationFailureMessage != nil },
                    set: { if !$0 { appState.library.libraryNavigationFailureMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(appState.library.libraryNavigationFailureMessage ?? "The sample switch was not completed. Your pending changes are preserved.")
            }
            .confirmationDialog(
                "Rebuild the damaged Library index?",
                isPresented: Binding(
                    get: { appState.library.libraryIndexRecoveryRootPath != nil },
                    set: { if !$0, appState.library.libraryIndexRecoveryRootPath != nil { appState.library.cancelLibraryIndexRecovery() } }
                ),
                titleVisibility: .visible
            ) {
                Button("Back up and rebuild") { appState.library.confirmLibraryIndexRecovery() }
                Button("Cancel", role: .cancel) { appState.library.cancelLibraryIndexRecovery() }
            } message: {
                Text("The saved index cannot be read. It will be rebuilt from the batch and sample files. Your damaged index is first copied, unchanged, to a new backup file next to it and is never deleted. Metadata that existed only in the damaged index cannot be guaranteed to come back.")
            }
            .sheet(item: $state.conditionDetailMeasurement) { measurement in
                MeasurementConditionDetailView(
                    measurement: measurement,
                    onLoadSidecar: { appState.library.loadSidecar(for: measurement) },
                    onSaveOverride: { id, value in
                        appState.library.saveConditionOverride(measurement: measurement, conditionId: id, value: value)
                    },
                    onRemoveOverride: { id in
                        appState.library.removeConditionOverride(measurement: measurement, conditionId: id)
                    },
                    onDismiss: { state.conditionDetailMeasurement = nil }
                )
            }
            .sheet(isPresented: Binding(
                get: { appState.library.isShowingChartAudit },
                set: { appState.library.isShowingChartAudit = $0 }
            )) {
                ChartAssetAuditView(
                    report: appState.library.chartAuditReport,
                    isRunning: appState.library.isChartAuditRunning,
                    message: appState.library.chartAuditMessage,
                    onRefresh: { appState.library.runChartAssetAudit() },
                    onDeleteSelected: { paths in
                        appState.library.deleteOrphanCharts(relativePaths: paths)
                    },
                    onDeleteAll: {
                        let report = appState.library.chartAuditReport
                        let allPaths = (report?.orphanImages ?? []).map(\.relativePath)
                            + (report?.orphanManifests ?? []).map(\.relativePath)
                        appState.library.deleteOrphanCharts(relativePaths: allPaths)
                    },
                    onCleanMissingRefs: { appState.library.cleanMissingReferences() },
                    onDismiss: { appState.library.isShowingChartAudit = false }
                )
            }
    }
}

/// Root-level `onChange` observers: selection reconciliation, projection
/// loading and interaction-state persistence.
private struct LibraryWorkspaceObservers: ViewModifier {
    @AppContext private var appState: any LibraryAppContext
    let state: LibraryWorkspaceState

    private var lib: LibraryFeatureStore { appState.library }

    func body(content: Content) -> some View {
        content
            .onChange(of: lib.libraryExistingGroups) { _, _ in refreshAndPersist() }
            .onChange(of: lib.librarySelectedPrefix) { _, _ in persist() }
            .onChange(of: lib.librarySelectedBatchId) { _, _ in persist() }
            .onChange(of: lib.librarySelectedSampleId) { _, _ in
                reloadProjection()
                persist()
            }
            .onChange(of: state.interactionSnapshot(appState: appState)) { _, _ in persist() }
            .onChange(of: appState.selectedArea) { oldArea, newArea in
                if newArea == .library, oldArea != .library {
                    state.didEnterLibraryArea(appState: appState)
                }
                if oldArea == .library, newArea != .library {
                    state.flushInteractionState(appState: appState)
                }
            }
    }

    private func refreshAndPersist() {
        appState.library.reconcileRouteWithLoadedData()
        state.syncDrawerSelection(appState: appState)
        persist()
    }

    private func reloadProjection() {
        appState.library.loadWorkbenchResultsForCurrentSelection()
        appState.library.loadMeasurementDataForCurrentSelection()
    }

    private func persist() {
        state.scheduleInteractionStatePersist(appState: appState)
    }
}
