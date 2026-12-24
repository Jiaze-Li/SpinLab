import Foundation

@MainActor extension LibraryFeatureStore {

    func incrementLibrarySelectionVersion() {
        librarySelectionVersion &+= 1
    }

    func restoreInteraction(
        libraryActiveSelectionSource: LibrarySelectionSource,
        librarySelectedPrefix: String?,
        librarySelectedBatchId: String?,
        librarySelectedSampleId: String?,
        libraryBrowserSelectedPrefix: String? = nil,
        libraryBrowserSelectedBatchId: String? = nil,
        libraryBrowserSelectedSampleId: String? = nil
    ) {
        self.libraryActiveSelectionSource = libraryActiveSelectionSource
        self.librarySelectedPrefix = librarySelectedPrefix
        self.librarySelectedBatchId = librarySelectedBatchId
        self.librarySelectedSampleId = librarySelectedSampleId
        self.libraryBrowserSelectedPrefix = libraryBrowserSelectedPrefix
        self.libraryBrowserSelectedBatchId = libraryBrowserSelectedBatchId
        self.libraryBrowserSelectedSampleId = libraryBrowserSelectedSampleId
    }

    func commitSelection() {
        onPersistInteractionSnapshot?()
    }

    func applyPreparedSyncReviewDecision() -> ApplyPreparedSyncReviewDecision {
        guard let review = libraryRefreshReview else {
            return .missingReview(message: "No sync review available. Run Sync Registry first.")
        }
        guard review.totalChangesCount > 0 else {
            return .noChanges(message: "No changes to apply.")
        }
        return .apply(totalChanges: review.totalChangesCount)
    }

    /// Moves Detail focus to the Browser. It never changes the Drawer sample being
    /// edited, so it needs no dirty-draft guard; Drawer changes go through `navigate(to:)`.
    func selectBrowserSample() -> SelectionChangeOutcome {
        applySelectionChange(.browser)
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

    func applySelectionChange(_ requested: LibraryPendingSelectionChange) -> SelectionChangeOutcome {
        switch requested {
        case let .drawer(prefix, batchId, sampleId):
            librarySelectedPrefix = prefix
            librarySelectedBatchId = batchId
            if let sampleId {
                librarySelectedSampleId = sampleId
            } else {
                librarySelectedSampleId = libraryExistingGroups[prefix]?
                    .first(where: { $0.batchId == batchId })?
                    .samples
                    .first?
                    .id
            }
            libraryActiveSelectionSource = .drawer
            commitSelection()
            incrementLibrarySelectionVersion()
            reconcileLibrarySampleEditingSelection()
            loadWorkbenchResultsForCurrentSelection()
            loadMeasurementDataForCurrentSelection()
            return .appliedDrawer(prefix: prefix, batchId: batchId, sampleId: librarySelectedSampleId)

        case .browser:
            // Focus moving to Browser must never touch the Drawer edit
            // session — no reconcile call here. Reconciliation only fires
            // when the Drawer's own selection identity actually changes
            // (the `.drawer` branch above).
            libraryActiveSelectionSource = .browser
            commitSelection()
            incrementLibrarySelectionVersion()
            loadWorkbenchResultsForCurrentSelection()
            loadMeasurementDataForCurrentSelection()
            return .appliedBrowser(
                prefix: libraryBrowserSelectedPrefix,
                batchId: libraryBrowserSelectedBatchId,
                sampleId: libraryBrowserSelectedSampleId
            )
        }
    }
}
