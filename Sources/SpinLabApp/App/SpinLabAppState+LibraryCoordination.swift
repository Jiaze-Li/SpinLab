import Foundation
import SpinLabCore

extension SpinLabAppState {

    static let syncStatusTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    func loadLibraryPreview() {
        libraryFeatureStore.loadLibraryPreview(
            resolvedRegistryPath: resolvedLibraryRegistryPath(),
            dataActor: dataActor,
            refreshActionablePreviewGroups: { [weak self] in
                self?.refreshActionablePreviewGroups()
            },
            onFailure: { [weak self] appError in
                guard let self else { return }
                present(error: appError, title: "Preview Load Failed")
                appLogger.warning(.library, "Library preview load failed", metadata: ["error": appError.localizedDescription])
            }
        )
    }

    func syncLibraryFromRegistry(onComplete: (() -> Void)? = nil) {
        appLogger.info(.function, "Library sync requested", metadata: ["area": "registry"])
        let resolvedPath = resolvedLibraryRegistryPath()
        libraryFeatureStore.syncLibraryFromRegistry(
            resolvedRegistryPath: resolvedPath,
            dataActor: dataActor,
            prepareLibrarySyncReview: { [weak self] in
                self?.libraryFeatureStore.prepareLibrarySyncReview()
            },
            refreshActionablePreviewGroups: { [weak self] in
                self?.refreshActionablePreviewGroups()
            },
            formatSyncDate: { Self.syncStatusTimeFormatter.string(from: $0) },
            onFailure: { [weak self] appError in
                guard let self else { return }
                present(error: appError, title: "Sync Preview Failed")
                appLogger.warning(.library, "Library sync preview failed", metadata: ["error": appError.localizedDescription])
            },
            onComplete: onComplete
        )
        if resolvedPath == nil {
            appLogger.warning(.library, "Library preview unavailable during sync request")
        }
    }

    func applyPreparedLibrarySyncReview() {
        switch libraryFeatureStore.applyPreparedSyncReviewDecision() {
        case let .missingReview(message):
            libraryFeatureStore.libraryDrawerError = message
            appLogger.warning(.library, "Apply all skipped: no sync review")
        case let .noChanges(message):
            libraryFeatureStore.libraryDrawerMessage = message
            appLogger.info(.library, "Apply all skipped: no pending changes")
        case let .apply(totalChanges):
            appLogger.info(.function, "Apply all requested", metadata: [
                "changes": "\(totalChanges)"
            ])
            libraryFeatureStore.refreshLibraryIncremental()
        }
    }

    func applySelectedRegistryDiff(batchId: String?) {
        switch libraryFeatureStore.applySelectedRegistryDiff(batchId: batchId) {
        case let .failure(message):
            appLogger.warning(.library, "Apply selected failed", metadata: [
                "batchId": batchId ?? "-",
                "reason": message
            ])
        case let .noPendingChanges(id, _):
            appLogger.info(.library, "Apply selected skipped: no pending changes", metadata: ["batchId": id])
        case let .success(rootURL, previewIndex, id, action, touched, _):
            commitLibraryMutation(rootURL: rootURL, previewIndex: previewIndex)
            libraryFeatureStore.libraryDrawerMessage = "Applied selected sync for \(id): \(action), \(touched) sample changes."
            appLogger.info(.function, "Apply selected completed", metadata: [
                "batchId": id,
                "action": action,
                "sampleChanges": "\(touched)"
            ])
        }
    }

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
        refreshActionablePreviewGroups()
    }

    func selectExistingDrawer(prefix: String, batchId: String, sampleId: String?) {
        let outcome = libraryFeatureStore.selectExistingDrawer(prefix: prefix, batchId: batchId, sampleId: sampleId)
        handleLibrarySelectionChangeOutcome(outcome)
    }

    func selectBrowserSample() {
        let outcome = libraryFeatureStore.selectBrowserSample()
        handleLibrarySelectionChangeOutcome(outcome)
    }

    /// Applies the Drawer selection with no dirty-draft guard. Only the
    /// navigation transaction calls this, after the guard cleared or the user
    /// resolved the prompt.
    func selectExistingDrawerUnguarded(prefix: String, batchId: String, sampleId: String?) {
        let outcome = libraryFeatureStore.applySelectionChange(.drawer(prefix: prefix, batchId: batchId, sampleId: sampleId))
        handleLibrarySelectionChangeOutcome(outcome)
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
        // a Registry/XLSX sync warning also sets that string, but the file IS saved and the draft cleared.
        switch libraryFeatureStore.saveLibrarySampleEdits() {
        case .success:
            // Saved (possibly with a sync warning). The warning stays visible: the "Sync Warning" alert was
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
        if let target = pending.target {
            commitNavigation(target)
        } else if let selection = pending.selection {
            handleLibrarySelectionChangeOutcome(libraryFeatureStore.applySelectionChange(selection))
        }
    }

    func updateLibraryRoot(to url: URL) {
        libraryFeatureStore.updateLibraryRoot(to: url)
        lastLibraryCacheValidationRootPath = nil
        lastLibraryCacheValidationAt = nil
        loadExistingDrawers()
    }

    func syncLibraryBackup() {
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

        libraryFeatureStore.libraryExistingGroups = buildPreviewGroups(from: index)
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
                    "Phone samples: the pickup token is not set up in the Keychain, so nothing was collected."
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
        let store = libraryFeatureStore.libraryStore
        Task { @MainActor in
            defer { phonePickupInFlight = false }
            do {
                let capturedLibraryId = try LibraryIdentityService.ensureLibraryId(
                    rootURL: capturedRootURL,
                    libraryStore: store
                )
                let verifyTargetLibrary: () -> String? = { [libraryFeatureStore] in
                    guard libraryFeatureStore.librarySettings.rootPath == capturedRootPath else {
                        return "Active Library changed during phone pickup; aborted safely."
                    }
                    guard !libraryFeatureStore.isLibraryReadOnly,
                          LibraryWriteLease.shared.allowsWrite(to: capturedRootURL) else {
                        return LibraryWriteLease.readOnlyMessage
                    }
                    guard (try? LibraryIdentityService.readLibraryId(rootURL: capturedRootURL)) == capturedLibraryId else {
                        return "Target Library identity changed during phone pickup; aborted safely."
                    }
                    return nil
                }

                let applier = phoneGrowthApplier(choices: choices)
                let knownIDs: () -> Set<String> = {
                    guard verifyTargetLibrary() == nil,
                          let index = try? store.readOnlyCompleteIndex(rootURL: capturedRootURL) else { return [] }
                    return Set(index.samples.flatMap { [$0.id] + ($0.sampleUID.map { [$0] } ?? []) })
                }
                let applyGrowthClosure: ((String, PhoneGrowthEnvelope) -> PhoneGrowthOutcome)? =
                    applier.map { applier in
                        { id, envelope in
                            if let mismatch = verifyTargetLibrary() { return .failed(mismatch) }
                            return applier.apply(submissionId: id, envelope: envelope)
                        }
                    }
                let createClosure: (CreateNativeSampleDraft) -> CreateNativeSampleOutcome = { [libraryMutationService] draft in
                    if let mismatch = verifyTargetLibrary() {
                        return .failure(error: .invalidInput(mismatch))
                    }
                    return libraryMutationService.createNativeSample(
                        draft: draft,
                        rootPath: capturedRootPath,
                        libraryStore: store,
                        settings: capturedSettings
                    )
                }

                var summary = PhonePickupSummary()
                do {
                    summary = try await PhoneSamplePickup.pickUpOperations(
                        transport: opsTransport,
                        rootURL: capturedRootURL,
                        libraryStore: store,
                        libraryId: capturedLibraryId,
                        choices: choices,
                        knownSampleIDs: knownIDs,
                        applyGrowth: applyGrowthClosure,
                        create: createClosure
                    )
                } catch PhonePickupTransportError.unexpectedResponse(let msg) where msg == "status 404" {
                    // Un-upgraded server without /api/desktop/ops: fall through to legacy /api/samples.
                }

                if verifyTargetLibrary() == nil {
                    do {
                        let legacySummary = try await PhoneSamplePickup.pickUp(
                            transport: transport,
                            choices: choices,
                            knownSampleIDs: knownIDs,
                            applyGrowth: applyGrowthClosure,
                            create: createClosure
                        )
                        summary.created += legacySummary.created
                        summary.rejected.append(contentsOf: legacySummary.rejected)
                        summary.failed.append(contentsOf: legacySummary.failed)
                        summary.markFailures += legacySummary.markFailures
                        summary.held.append(contentsOf: legacySummary.held)
                        if let legacyIndex = legacySummary.lastIndex { summary.lastIndex = legacyIndex }
                    } catch {
                        summary.failed.append("Legacy queue: \(error.localizedDescription)")
                    }
                }

                guard verifyTargetLibrary() == nil else { return }
                if let index = summary.lastIndex { applyExistingIndex(index) }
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

    func commitLibraryMutation(
        rootURL: URL,
        previewIndex: LibraryIndex?,
        precomputedDiff: LibraryDiff? = nil,
        precomputedReview: LibraryRefreshReview? = nil
    ) {
        let outcome: LibraryCommitMutationOutcome
        do {
            outcome = try libraryMutationService.commitMutation(
                rootURL: rootURL,
                previewIndex: previewIndex,
                precomputedDiff: precomputedDiff,
                precomputedReview: precomputedReview,
                librarySyncService: libraryFeatureStore.librarySyncService
            )
        } catch {
            libraryFeatureStore.libraryDrawerMessage = nil
            libraryFeatureStore.libraryDrawerError = "Index refresh stopped: \(error.localizedDescription)"
            return
        }
        applyExistingIndex(outcome.syncedIndex)

        libraryFeatureStore.libraryRefreshReview = outcome.plan.review
        libraryFeatureStore.refreshSyncChangeIndicators(using: libraryMutationService)
        if let diff = outcome.plan.diff, let baseline = outcome.plan.baselineIndexForPreview {
            refreshActionablePreviewGroups(precomputedDiff: diff, baselineIndex: baseline)
        } else {
            refreshActionablePreviewGroups()
        }

        libraryFeatureStore.librarySettings.lastRefreshAt = outcome.plan.lastRefreshAt
        libraryFeatureStore.librarySettingsStore.save(libraryFeatureStore.librarySettings)
    }

    func handleLibrarySelectionChangeOutcome(_ outcome: LibraryFeatureStore.SelectionChangeOutcome) {
        switch outcome {
        case .deferred:
            break
        case let .appliedDrawer(prefix, batchId, sampleId):
            libraryFeatureStore.refreshSelectedDrawerAppliedMeasurementsIfNeeded()
            appLogger.info(.ui, "Existing drawer selected", metadata: [
                "prefix": prefix,
                "batchId": batchId,
                "sampleId": sampleId ?? "-"
            ])
        case let .appliedBrowser(prefix, batchId, sampleId):
            appLogger.info(.usage, "Pending browser selection updated", metadata: [
                "prefix": prefix ?? "-",
                "batchId": batchId ?? "-",
                "sampleId": sampleId ?? "-"
            ])
        }
    }

    private func buildPreviewGroups(from preview: LibraryPreview) -> [String: [LibraryPreviewBatchGroup]] {
        buildPreviewGroups(from: preview.index)
    }

    private func buildPreviewGroups(from index: LibraryIndex) -> [String: [LibraryPreviewBatchGroup]] {
        libraryPreviewComputationService.buildPreviewGroups(from: index)
    }

    func refreshActionablePreviewGroups(precomputedDiff: LibraryDiff? = nil, baselineIndex: LibraryIndex? = nil) {
        guard let preview = libraryFeatureStore.libraryPreview else {
            libraryFeatureStore.libraryPreviewGroups = [:]
            libraryFeatureStore.libraryPreviewMessage = "No preview loaded."
            return
        }
        let state = libraryFeatureStore.librarySyncService.buildActionablePreviewState(
            preview: preview,
            precomputedDiff: precomputedDiff,
            baselineIndex: baselineIndex,
            rootPath: libraryFeatureStore.librarySettings.rootPath,
            previewComputationService: libraryPreviewComputationService
        )
        libraryFeatureStore.libraryPreviewGroups = state.groups
        libraryFeatureStore.libraryPreviewMessage = state.message
    }
}
