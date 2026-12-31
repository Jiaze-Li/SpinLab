import Foundation
import SpinLabCore

extension SpinLabAppState {

    static let syncStatusTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    func loadExistingDrawers() {
        libraryFeatureStore.syncBatchPrefixesFromRulesBook()
        guard let index = libraryFeatureStore.loadExistingDrawersIndexForCurrentRoot() else {
            libraryFeatureStore.libraryExistingGroups = [:]
            libraryFeatureStore.libraryExistingBatchesByID = [:]
            libraryFeatureStore.libraryTrashedSamples = []
            inboxFeatureStore.clearDrawerMatchCandidates()
            libraryFeatureStore.libraryExistingMessage = libraryFeatureStore.librarySettings.rootPath == nil
                ? "No Library Root selected."
                : "Library Root not found."
            libraryFeatureStore.librarySelectedPrefix = nil
            libraryFeatureStore.librarySelectedBatchId = nil
            libraryFeatureStore.librarySelectedSampleId = nil
            libraryFeatureStore.commitSelection()
            refreshPendingDrawerMatches()
            return
        }
        applyExistingIndex(index)
    }

    func validateLibraryCacheOnAppear() {
        guard let rootPath = libraryFeatureStore.librarySettings.rootPath else {
            return
        }
        let now = Date()
        if lastLibraryCacheValidationRootPath == rootPath,
           let lastLibraryCacheValidationAt,
           now.timeIntervalSince(lastLibraryCacheValidationAt) < 12 {
            return
        }
        lastLibraryCacheValidationRootPath = rootPath
        lastLibraryCacheValidationAt = now

        let rootURL = URL(fileURLWithPath: rootPath)
        guard libraryFeatureStore.libraryStore.needsIndexRefresh(rootURL: rootURL) else {
            return
        }
        // Source files are newer than the persisted index: show their current
        // state without rewriting the index. Persisting is an explicit user action.
        loadExistingDrawers()
    }

    /// Applies the Drawer selection with no dirty-draft guard. Only the
    /// navigation transaction calls this, after the guard cleared or the user
    /// resolved the prompt.
    func selectExistingDrawerUnguarded(prefix: String, batchId: String, sampleId: String?) {
        libraryFeatureStore.selectDrawer(prefix: prefix, batchId: batchId, sampleId: sampleId)
        libraryFeatureStore.refreshSelectedDrawerAppliedMeasurementsIfNeeded()
        appLogger.info(.ui, "Existing drawer selected", metadata: [
            "prefix": prefix,
            "batchId": batchId,
            "sampleId": libraryFeatureStore.librarySelectedSampleId ?? "-"
        ])
    }

    /// Save → then run the waiting request. A failed save runs nothing and keeps
    /// Route, Selection, Focus and Draft exactly as they were.
    func saveAndContinuePendingLibrarySelectionChange() {
        guard libraryFeatureStore.hasPendingSelectionChange() else {
            return
        }
        guard !libraryFeatureStore.pendingNavigationIsStale() else {
            libraryFeatureStore.cancelPendingSelectionChange()
            return
        }
        // Decide on the real save outcome, never on librarySampleEditError: a sample that was saved with
        // a warning (history) also sets that string, but the file IS saved and the draft cleared.
        switch libraryFeatureStore.saveLibrarySampleEdits() {
        case .success:
            // Saved (possibly with a warning). It stays visible: the "Saved with a Warning" alert was
            // raised by the save itself and librarySampleEditMessage/Error keep the explicit text.
            break
        case let .failure(error):
            // The legacy Detail editor already presents the save error itself;
            // raise the host alert only where no editor is on screen (Gallery),
            // so a single failure never produces two popups.
            if libraryFeatureStore.currentRoute.isWorkflowGallery {
                libraryFeatureStore.libraryNavigationFailureMessage = error.localizedDescription
            }
            return
        case nil:
            if libraryFeatureStore.currentRoute.isWorkflowGallery {
                libraryFeatureStore.libraryNavigationFailureMessage = "Save could not start."
            }
            return
        }
        continuePendingNavigation()
    }

    /// Discard the explicitly bound Drawer draft → then run the waiting request.
    func discardAndContinuePendingLibrarySelectionChange() {
        guard libraryFeatureStore.hasPendingSelectionChange() else {
            return
        }
        guard !libraryFeatureStore.pendingNavigationIsStale() else {
            libraryFeatureStore.cancelPendingSelectionChange()
            return
        }
        libraryFeatureStore.discardEditingSelectedLibrarySample()
        continuePendingNavigation()
    }

    func continuePendingNavigation() {
        guard let pending = libraryFeatureStore.takePendingNavigation() else {
            return
        }
        commitNavigation(pending.target)
    }

    func updateLibraryRoot(to url: URL) {
        libraryFeatureStore.updateLibraryRoot(to: url)
        lastLibraryCacheValidationRootPath = nil
        lastLibraryCacheValidationAt = nil
        loadExistingDrawers()
    }

    @discardableResult func syncLibraryBackup() -> Task<Void, Never>? {
        libraryFeatureStore.syncLibraryBackup(formatSyncDate: { Self.syncStatusTimeFormatter.string(from: $0) })
    }

    func applyExistingIndex(_ index: LibraryIndex) {
        publishFeatureStore.libraryChanged()
        libraryFeatureStore.libraryExistingBatchesByID = Dictionary(
            index.batches.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let activeSamples = index.samples.filter { !$0.isTrashed }
        let trashedSamples = index.samples
            .filter(\.isTrashed)
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        libraryFeatureStore.libraryTrashedSamples = trashedSamples

        guard !activeSamples.isEmpty else {
            libraryFeatureStore.libraryExistingGroups = [:]
            inboxFeatureStore.clearDrawerMatchCandidates()
            libraryFeatureStore.libraryExistingMessage = "No existing drawers found."
            libraryFeatureStore.librarySelectedPrefix = nil
            libraryFeatureStore.librarySelectedBatchId = nil
            libraryFeatureStore.librarySelectedSampleId = nil
            libraryFeatureStore.commitSelection()
            libraryFeatureStore.librarySampleEditDraft = nil
            libraryFeatureStore.libraryState.sampleEditBaseSample = nil
            libraryFeatureStore.libraryState.sampleEditOriginalDraft = nil
            refreshPendingDrawerMatches()
            return
        }

        libraryFeatureStore.libraryExistingGroups = libraryPreviewComputationService.buildPreviewGroups(from: index)
        inboxFeatureStore.rebuildDrawerMatchCandidates(from: activeSamples)
        libraryFeatureStore.libraryExistingMessage = "Loaded existing drawers: \(activeSamples.count) samples"
        libraryFeatureStore.normalizeLibrarySelection()
        libraryFeatureStore.refreshSelectedDrawerAppliedMeasurementsIfNeeded()
        libraryFeatureStore.reconcileLibrarySampleEditingSelection()
        refreshPendingDrawerMatches()
    }

    @discardableResult
    func createNativeSample(draft: CreateNativeSampleDraft) -> CreateNativeSampleOutcome {
        libraryFeatureStore.libraryDrawerError = nil
        libraryFeatureStore.libraryDrawerMessage = nil
        let outcome = libraryMutationService.createNativeSample(
            draft: draft,
            rootPath: libraryFeatureStore.librarySettings.rootPath,
            libraryStore: libraryFeatureStore.libraryStore,
            settings: libraryFeatureStore.librarySettings
        )
        switch outcome {
        case let .success(sample, batch, syncedIndex):
            applyExistingIndex(syncedIndex)
            let prefix = LibrarySort.batchSortKey(batch.id).prefix
            navigate(to: .libraryDrawer(prefix: prefix, batchId: batch.id, sampleId: sample.id))
            libraryFeatureStore.libraryDrawerMessage = "Created sample \(sample.displayName)."
            return .success(sample: sample, batch: batch, syncedIndex: syncedIndex)
        case let .failure(error):
            libraryFeatureStore.libraryDrawerError = error.localizedDescription
            return .failure(error: error)
        }
    }

    @discardableResult
    func saveSampleNotes(sample: LibrarySample, notes: String) -> Bool {
        libraryFeatureStore.libraryDrawerError = nil
        libraryFeatureStore.libraryDrawerMessage = nil
        guard let rootPath = libraryFeatureStore.librarySettings.rootPath, !rootPath.isEmpty else {
            libraryFeatureStore.libraryDrawerError = "Select a Library Root first."
            return false
        }
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        let expectedHash = LibraryNoteService.notesHash(for: sample.initialDisplayNotes)
        let noteService = LibraryNoteService(libraryStore: libraryFeatureStore.libraryStore)
        do {
            try noteService.setNote(
                sample: sample,
                newNotes: notes,
                expectedNotesHash: expectedHash,
                rootURL: rootURL
            )
            loadExistingDrawers()
            libraryFeatureStore.libraryDrawerMessage = "Saved notes for \(sample.displayName)."
            return true
        } catch {
            libraryFeatureStore.libraryDrawerError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func saveBatchGrowthEdits(_ updatedBatch: LibraryBatch) -> Bool {
        libraryFeatureStore.libraryDrawerError = nil
        libraryFeatureStore.libraryDrawerMessage = nil
        guard let rootPath = libraryFeatureStore.librarySettings.rootPath, !rootPath.isEmpty else {
            libraryFeatureStore.libraryDrawerError = "Select a Library Root first."
            return false
        }
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        do {
            try libraryFeatureStore.libraryStore.updateBatch(updatedBatch, rootURL: rootURL)
            loadExistingDrawers()
            libraryFeatureStore.libraryDrawerMessage = "Updated batch \(updatedBatch.id)."
            return true
        } catch {
            libraryFeatureStore.libraryDrawerError = error.localizedDescription
            return false
        }
    }

    func evaluateSampleEmptyCheck(sample: LibrarySample) -> LibrarySampleEmptyCheckResult {
        libraryMutationService.evaluateSampleEmptyCheck(
            sample: sample,
            rootPath: libraryFeatureStore.librarySettings.rootPath,
            libraryStore: libraryFeatureStore.libraryStore
        )
    }

    @discardableResult
    func moveSampleToTrash(_ sample: LibrarySample) -> Bool {
        libraryFeatureStore.libraryDrawerError = nil
        libraryFeatureStore.libraryDrawerMessage = nil
        let result = libraryMutationService.moveSampleToTrash(
            sample: sample,
            rootPath: libraryFeatureStore.librarySettings.rootPath,
            libraryStore: libraryFeatureStore.libraryStore
        )
        switch result {
        case let .success(syncedIndex):
            if libraryFeatureStore.librarySelectedSampleId == sample.id {
                libraryFeatureStore.librarySampleEditDraft = nil
                libraryFeatureStore.libraryState.sampleEditBaseSample = nil
                libraryFeatureStore.libraryState.sampleEditOriginalDraft = nil
            }
            applyExistingIndex(syncedIndex)
            libraryFeatureStore.libraryDrawerMessage = "Moved \(sample.displayName) to Trash."
            return true
        case let .failure(error):
            libraryFeatureStore.libraryDrawerError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func restoreSampleFromTrash(_ sample: LibrarySample) -> Bool {
        libraryFeatureStore.libraryDrawerError = nil
        libraryFeatureStore.libraryDrawerMessage = nil
        let result = libraryMutationService.restoreSampleFromTrash(
            sample: sample,
            rootPath: libraryFeatureStore.librarySettings.rootPath,
            libraryStore: libraryFeatureStore.libraryStore
        )
        switch result {
        case let .success(syncedIndex):
            applyExistingIndex(syncedIndex)
            libraryFeatureStore.libraryDrawerMessage = "Restored \(sample.displayName)."
            return true
        case let .failure(error):
            libraryFeatureStore.libraryDrawerError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func permanentlyDeleteTrashedSample(_ sample: LibrarySample) -> Bool {
        libraryFeatureStore.libraryDrawerError = nil
        libraryFeatureStore.libraryDrawerMessage = nil
        let result = libraryMutationService.permanentlyDeleteTrashedSample(
            sample: sample,
            rootPath: libraryFeatureStore.librarySettings.rootPath,
            libraryStore: libraryFeatureStore.libraryStore
        )
        switch result {
        case let .success(syncedIndex):
            applyExistingIndex(syncedIndex)
            libraryFeatureStore.libraryDrawerMessage = "Permanently deleted \(sample.displayName)."
            return true
        case let .failure(error):
            libraryFeatureStore.libraryDrawerError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func emptyTrash() -> Bool {
        libraryFeatureStore.libraryDrawerError = nil
        libraryFeatureStore.libraryDrawerMessage = nil
        let trashed = libraryFeatureStore.libraryTrashedSamples
        guard !trashed.isEmpty else { return true }
        let outcome = libraryMutationService.emptyTrash(
            samples: trashed,
            rootPath: libraryFeatureStore.librarySettings.rootPath,
            libraryStore: libraryFeatureStore.libraryStore
        )
        if let lastIndex = outcome.lastIndex {
            applyExistingIndex(lastIndex)
        }
        if let failure = outcome.failureMessage {
            libraryFeatureStore.libraryDrawerError = failure
            return false
        }
        libraryFeatureStore.libraryDrawerMessage = "Emptied Trash (\(outcome.deletedCount) sample(s))."
        return true
    }

    /// Collects samples submitted from the phone page. Runs at launch (silent when the pickup token
    /// is not set up) and on the manual refresh (then says so). Never navigates away from the user's view.
    func pickUpPhoneSamples(
        manual: Bool,
        tokenProvider: (any PhoneAccessTokenProviding)? = nil,
        makeTransport: ((PhoneAccessToken) -> any PendingSampleTransport)? = nil,
        makeOpsTransport: ((PhoneAccessToken) -> any PhoneOperationTransport)? = nil
    ) {
        guard !isIsolatedLaunch() else {
            if manual {
                libraryFeatureStore.libraryDrawerMessage =
                    "Isolated test mode: production phone intake is disabled."
            }
            return
        }
        guard !phonePickupInFlight else { return }
        guard let rootPath = libraryFeatureStore.librarySettings.rootPath, !rootPath.isEmpty else { return }
        // Read-only: do not fetch (and acknowledge) phone samples we cannot save.
        guard !libraryFeatureStore.isLibraryReadOnly else {
            if manual { libraryFeatureStore.libraryDrawerError = LibraryWriteLease.readOnlyMessage }
            return
        }
        let resolvedTokenProvider = tokenProvider ?? phoneAccessTokenProvider()
        let resolvedMakeTransport = makeTransport ?? makePendingSampleTransport
        let resolvedMakeOpsTransport = makeOpsTransport ?? makePhoneOperationTransport
        guard let token = resolvedTokenProvider.token() else {
            if manual {
                libraryFeatureStore.libraryDrawerMessage =
                    "Phone samples: the pickup token is not set up in the Keychain or could not be read, so nothing was collected. Try again."
            }
            return
        }
        phonePickupInFlight = true
        let transport = resolvedMakeTransport(token)
        let opsTransport = resolvedMakeOpsTransport(token)
        let choices = NativeSampleSubstrateChoices.current()
        let capturedRootPath = rootPath
        let capturedRootURL = URL(fileURLWithPath: capturedRootPath, isDirectory: true)
        let capturedSettings = libraryFeatureStore.librarySettings
        let store = LibraryStore(fileManager: libraryFeatureStore.libraryStore.fileManager) // the run is off the main thread; caches are not shared
        let intake = PhoneIntakeRun(
            rootURL: capturedRootURL,
            libraryStore: store,
            settings: capturedSettings,
            choices: choices,
            growthApplier: phoneGrowthApplier(choices: choices, store: store),
            opsTransport: opsTransport,
            legacyTransport: transport,
            callerStopReason: { [libraryFeatureStore] in
                guard libraryFeatureStore.librarySettings.rootPath == capturedRootPath else {
                    return "Active Library changed during phone pickup; aborted safely."
                }
                return libraryFeatureStore.isLibraryReadOnly ? LibraryWriteLease.readOnlyMessage : nil
            }
        )
        Task { @MainActor in
            defer { phonePickupInFlight = false }
            do {
                let outcome = try await intake.run()
                guard outcome.stopReason == nil else { return }
                let summary = outcome.summary
                if let index = summary.lastIndex { applyExistingIndex(index) }
                // A Result, Note or photo changes the web page too, not only a new sample.
                if summary.needsLibraryPublish { publishFeatureStore.libraryChanged() }
                libraryFeatureStore.growthRevision += 1
                heldPhoneSubmissions = summary.held
                if summary.created > 0 || summary.hasProblems || manual {
                    if summary.hasProblems {
                        libraryFeatureStore.libraryDrawerError = summary.message
                    } else {
                        libraryFeatureStore.libraryDrawerMessage = summary.message
                    }
                }
            } catch {
                if manual { libraryFeatureStore.libraryDrawerError = "Phone samples: \(error.localizedDescription)" }
                appLogger.warning(.library, "Phone sample pickup failed", metadata: ["error": error.localizedDescription])
            }
        }
    }

    /// Brings the saved index in line with the files after a Library change, and shows it.
    func commitLibraryMutation(rootURL: URL) {
        let syncedIndex: LibraryIndex
        do {
            syncedIndex = try libraryFeatureStore.libraryStore.syncIndexFromFilesystem(rootURL: rootURL)
        } catch {
            libraryFeatureStore.libraryDrawerMessage = nil
            libraryFeatureStore.libraryDrawerError = "Index refresh stopped: \(error.localizedDescription)"
            return
        }
        applyExistingIndex(syncedIndex)
        libraryFeatureStore.librarySettings.lastRefreshAt = Date()
        libraryFeatureStore.librarySettingsStore.saveLoggingFailure(libraryFeatureStore.librarySettings)
    }
}
