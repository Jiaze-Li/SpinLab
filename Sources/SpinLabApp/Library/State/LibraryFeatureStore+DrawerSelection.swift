import Foundation

@MainActor extension LibraryFeatureStore {

    func incrementLibrarySelectionVersion() {
        librarySelectionVersion &+= 1
    }

    func restoreInteraction(
        librarySelectedPrefix: String?,
        librarySelectedBatchId: String?,
        librarySelectedSampleId: String?
    ) {
        self.librarySelectedPrefix = librarySelectedPrefix
        self.librarySelectedBatchId = librarySelectedBatchId
        self.librarySelectedSampleId = librarySelectedSampleId
    }

    func commitSelection() {
        onPersistInteractionSnapshot?()
    }

    func takePendingNavigation() -> LibraryPendingNavigation? {
        guard let pending = libraryState.pendingNavigation else {
            return nil
        }
        libraryState.pendingNavigation = nil
        libraryPendingSelectionChangePrompt = nil
        return pending
    }

    func cancelPendingSelectionChange() {
        libraryState.pendingNavigation = nil
        libraryPendingSelectionChangePrompt = nil
    }

    func hasPendingSelectionChange() -> Bool {
        libraryState.pendingNavigation != nil
    }

    /// Records a deferred navigation behind the dirty-draft prompt. Returns
    /// `true` when `candidate` is now (or already was) the waiting request;
    /// `false` when a *different* request is already waiting — the existing
    /// request is never silently overwritten.
    func deferNavigation(_ candidate: LibraryPendingNavigation, prompt: String) -> Bool {
        if let waiting = libraryState.pendingNavigation {
            return waiting.target == candidate.target
        }
        libraryState.pendingNavigation = candidate
        libraryPendingSelectionChangePrompt = prompt
        return true
    }

    var currentDraftBinding: LibraryPendingNavigation.DraftBinding {
        .init(prefix: librarySelectedPrefix, batchId: librarySelectedBatchId, sampleId: librarySelectedSampleId)
    }

    /// True when the waiting request was deferred for a draft that is no longer
    /// the one being edited (selection moved underneath it).
    func pendingNavigationIsStale() -> Bool {
        guard let bound = libraryState.pendingNavigation?.boundDraft else {
            return false
        }
        return !isCurrentDrawerIdentity(prefix: bound.prefix, batchId: bound.batchId, sampleId: bound.sampleId)
    }

    /// Whether `identity` is the Drawer sample currently being edited.
    func isCurrentDrawerIdentity(prefix: String?, batchId: String?, sampleId: String?) -> Bool {
        librarySelectedPrefix == prefix
            && librarySelectedBatchId == batchId
            && librarySelectedSampleId == sampleId
    }

    /// Data-driven (not user) route repair: a Sample Workspace whose Batch no
    /// longer exists falls back to Management.
    func reconcileRouteWithLoadedData() {
        guard case let .sampleWorkspace(prefix, batchId) = currentRoute else {
            return
        }
        let exists = libraryExistingGroups[prefix]?.contains(where: { $0.batchId == batchId }) == true
        if !exists {
            selectManagement()
        }
    }

    func normalizeLibrarySelection() {
        let output = LibrarySelectionSync.syncDrawerSelection(
            input: .init(
                selectedPrefix: librarySelectedPrefix,
                selectedBatchId: librarySelectedBatchId,
                selectedSampleId: librarySelectedSampleId
            ),
            existingGroupsByPrefix: libraryExistingGroups
        )

        librarySelectedPrefix = output.selectedPrefix
        librarySelectedBatchId = output.selectedBatchId
        librarySelectedSampleId = output.selectedSampleId

        guard output.selectedPrefix != nil, output.selectedBatchId != nil else {
            return
        }
        commitSelection()
    }

    /// Selects a Drawer sample (the first one of the batch when none is named) and loads what its page shows.
    func selectDrawer(prefix: String, batchId: String, sampleId: String?) {
        librarySelectedPrefix = prefix
        librarySelectedBatchId = batchId
        librarySelectedSampleId = sampleId ?? libraryExistingGroups[prefix]?
            .first(where: { $0.batchId == batchId })?
            .samples
            .first?
            .id
        commitSelection()
        incrementLibrarySelectionVersion()
        reconcileLibrarySampleEditingSelection()
    }

    func selectedExistingDrawerSample() -> LibrarySample? {
        guard let prefix = librarySelectedPrefix,
              let batchId = librarySelectedBatchId,
              let sampleId = librarySelectedSampleId else {
            return nil
        }
        let groups = libraryExistingGroups[prefix] ?? []
        guard let group = groups.first(where: { $0.batchId == batchId }) else {
            return nil
        }
        return group.samples.first(where: { $0.id == sampleId })
    }

    /// The Sample's history, or why it cannot be read.
    func sampleChangeLog(for sample: LibrarySample) -> (entries: [LibrarySampleChangeLogEntry], error: String?) {
        guard let rootPath = librarySettings.rootPath else { return ([], nil) }
        do { return (try libraryStore.changeLogs.sampleChangeLog(for: sample, rootURL: URL(fileURLWithPath: rootPath)), nil) } catch {
            return ([], error.localizedDescription)
        }
    }
}
