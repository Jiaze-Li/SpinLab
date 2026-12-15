import Foundation
import SpinLabDomain

extension SpinLabAppState {

    func applySelectedPendingImport() {
        inboxFacade.applySelectedPending()
    }

    func applyAllPendingImports() {
        inboxFacade.applyAllPending()
    }

    func performApplySelectedPendingImport() {
        runApply(scope: .selected(selectedPendingImportID))
    }

    func performApplyAllPendingImports() {
        guard !applyProgressState.isRunning else {
            return
        }
        runApply(scope: .all)
    }

    private func runApply(scope: ApplyCoordinator.ApplyScope) {
        guard let libraryRootURL = resolvedLibraryRootURLForApply() else {
            return
        }
        let workspaceByPendingID = interactionValue(\.inboxWorkspaceByPendingID)
        let pendingImportsForScope: [SpinLabDomain.PendingImport]
        switch scope {
        case .all:
            if case .v2 = LibraryLayoutRouter.resolve(rootURL: libraryRootURL) {
                pendingImportsForScope = inboxFeatureStore.pendingImports.filter { pending in
                    let key = InteractionSnapshotKeyCodec.dictionaryKey(for: pending.id)
                    return InboxArchiveApplyService.canApplyV2(
                        draft: workspaceByPendingID[key]?.draft, isValidActiveSample: { isValidActiveV2TargetSampleUID($0) }
                    )
                }
            } else {
                pendingImportsForScope = inboxFeatureStore.pendingImports.filter { pending in
                    let key = InteractionSnapshotKeyCodec.dictionaryKey(for: pending.id)
                    let draftOverride = workspaceByPendingID[key]?.draft
                    if case .allGood = pendingTagReadiness(for: pending, draftOverride: draftOverride) {
                        return true
                    }
                    return false
                }
            }
        case .selected:
            pendingImportsForScope = inboxFeatureStore.pendingImports
        }

        let context = applyCoordinator.resolveContext(
            libraryRootURL: libraryRootURL,
            pendingImports: pendingImportsForScope,
            routingSnapshotFor: { pending in
                self.routingSnapshotForApply(for: pending)
            },
            libraryStore: libraryFeatureStore.libraryStore
        )
        applyProgressState = .init(
            isRunning: true,
            totalCount: 0,
            processedCount: 0,
            appliedCount: 0,
            skippedCount: 0,
            failedCount: 0,
            currentFileName: ""
        )

        Task { @MainActor in
            var appliedSourceIDs: Set<String> = []
            let outcome = await applyCoordinator.apply(
                scope: scope,
                context: context,
                libraryStore: libraryFeatureStore.libraryStore,
                applyService: inboxArchiveApplyService,
                draftFor: { pendingID in
                    workspaceByPendingID[InteractionSnapshotKeyCodec.dictionaryKey(for: pendingID)]?.draft
                },
                workflowDefinitions: workflowDefinitions,
                onProgress: { [weak self] update in
                    self?.applyProgressState = .init(
                        isRunning: true, totalCount: update.totalCount, processedCount: update.processedCount,
                        appliedCount: update.appliedCount, skippedCount: update.skippedCount,
                        failedCount: update.failedCount, currentFileName: update.currentFileName
                    )
                },
                onAutoPlotTriggers: { [weak self] triggers in
                    self?.autoPlotRunner.enqueue(triggers: triggers, libraryStore: self?.libraryFeatureStore.libraryStore ?? LibraryStore())
                },
                onV2TargetResults: { [weak self] pendingID, results in
                    appliedSourceIDs.formUnion(results.compactMap(\.sourceID))
                    self?.recordV2TargetResults(pendingID: pendingID, results: results)
                }
            )
            finalizeApplyOutcome(outcome, appliedSourceIDs: appliedSourceIDs)
            applyProgressState = .init()
        }
    }

    private func finalizeApplyOutcome(_ outcome: InboxApplyOutcome, appliedSourceIDs: Set<String>) {
        let processedIDs = outcome.processedIDs

        inboxFeatureStore.applyPending(processedIDs: processedIDs)
        for pendingID in processedIDs {
            updateInteractionEntryValue(for: pendingID, in: \.inboxWorkspaceByPendingID, value: nil, source: "applyPendingFinalize")
        }

        switch outcome {
        case .nothingToApply:
            appLogger.info(.import, "Apply skipped: no matched pending imports")
        case let .success(appliedIDs, skippedIDs, _):
            inboxFeatureStore.lastApplySummary = InboxApplySummaryFormatter.summary(appliedCount: appliedIDs.count, skippedCount: skippedIDs.count, addedDevices: outcome.addedDevices)
            if !outcome.addedDevices.isEmpty { libraryFeatureStore.libraryDrawerMessage = outcome.addedDevices.map { "new device \($0)" }.joined(separator: ", ") }
            appLogger.info(.import, "Apply completed", metadata: ["appliedCount": "\(appliedIDs.count)", "skippedCount": "\(skippedIDs.count)", "addedDevices": outcome.addedDevices.joined(separator: ", ")])
            if !appliedIDs.isEmpty { libraryFeatureStore.syncLibraryFromFiles() }
            if !appliedSourceIDs.isEmpty { workbenchFeatureStore.sampleWorkTracker.recordRecentImport(sourceIDs: appliedSourceIDs, queueStillHasPending: !inboxFeatureStore.pendingImports.isEmpty) }
        case let .partialSuccess(appliedIDs, skippedIDs, failedIDs, _):
            inboxFeatureStore.lastApplySummary = InboxApplySummaryFormatter.summary(appliedCount: appliedIDs.count, skippedCount: skippedIDs.count, failedCount: failedIDs.count, addedDevices: outcome.addedDevices)
            appLogger.warning(.import, "Apply partially completed", metadata: ["appliedCount": "\(appliedIDs.count)", "skippedCount": "\(skippedIDs.count)", "failedCount": "\(failedIDs.count)", "addedDevices": outcome.addedDevices.joined(separator: ", ")])
            if !appliedIDs.isEmpty { libraryFeatureStore.syncLibraryFromFiles() }
            if !appliedSourceIDs.isEmpty { workbenchFeatureStore.sampleWorkTracker.recordRecentImport(sourceIDs: appliedSourceIDs, queueStillHasPending: !inboxFeatureStore.pendingImports.isEmpty) }
            present(error: .state(InboxApplySummaryFormatter.partialErrorDetail(appliedCount: appliedIDs.count, skippedCount: skippedIDs.count, failedCount: failedIDs.count, addedDevices: outcome.addedDevices)), title: "Apply Partially Completed")
        case let .failure(message):
            inboxFeatureStore.lastApplySummary = "Apply failed: \(message)"
            appLogger.error(.import, "Apply failed", metadata: ["reason": message])
            present(error: .io(message), title: "Apply Failed")
        }

        bumpAppStateRevision()
    }

    private func routingSnapshotForApply(
        for pending: SpinLabDomain.PendingImport
    ) -> SpinLabDomain.PendingRoutingSnapshot {
        if let cached = inboxFeatureStore.cachedPendingRoutingSnapshot(for: pending.id) {
            return cached
        }
        return inboxFeatureStore.pendingRoutingSnapshot(for: pending)
    }

    private func resolvedLibraryRootURLForApply() -> URL? {
        guard let rootPath = libraryFeatureStore.librarySettings.rootPath?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rootPath.isEmpty else {
            present(error: .validation("Library Root is not configured."), title: "Apply Failed")
            return nil
        }
        return URL(fileURLWithPath: rootPath)
    }
}
