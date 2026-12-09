import Foundation
import SpinLabCore

enum LibraryRefreshIncrementalMutationOutcome {
    case failure(message: String)
    case success(rootURL: URL, previewIndex: LibraryIndex, message: String)
    /// Some changes were applied and some were not (or the index could not be brought in
    /// line). Files DID change, so callers must refresh, but must not report success.
    case partial(rootURL: URL, previewIndex: LibraryIndex, message: String)
}

enum LibraryCreateDrawersMutationOutcome {
    case failure(message: String)
    case success(rootURL: URL, previewIndex: LibraryIndex, createdCount: Int, message: String)
    case partial(rootURL: URL, previewIndex: LibraryIndex, createdCount: Int, message: String)
}

enum LibraryDeleteDrawerMutationOutcome {
    case failure(message: String)
    case success(rootURL: URL, previewIndex: LibraryIndex?, message: String)
}

struct LibraryCommitMutationOutcome {
    var syncedIndex: LibraryIndex
    var plan: CommitLibraryMutationPlan
}

struct LibrarySyncChangeIndicators {
    var batchStatusByID: [String: LibrarySyncBatchStatus]
    var sampleChangesByID: [String: [LibraryFieldChange]]
    var batchChangesByID: [String: [LibraryFieldChange]]
}

enum LibraryPrepareSyncReviewMutationOutcome {
    case failure(message: String)
    case success(
        review: LibraryRefreshReview,
        diff: LibraryDiff,
        baselineIndex: LibraryIndex,
        message: String,
        indicators: LibrarySyncChangeIndicators
    )
}

enum LibraryConfirmNumericRefreshOutcome {
    case failure(message: String)
    case success(updatedReview: LibraryRefreshReview, appliedCount: Int, lastRefreshAt: Date)
}

struct LibraryMutationService {
    func refreshIncremental(
        librarySyncService: LibrarySyncService,
        preview: LibraryPreview?,
        rootPath: String?,
        settings: LibrarySettings
    ) -> LibraryRefreshIncrementalMutationOutcome {
        let planResult = librarySyncService.planIncrementalRefresh(
            preview: preview,
            rootPath: rootPath
        )
        let plan: RefreshLibraryIncrementalPlan
        switch planResult {
        case let .failure(message):
            return .failure(message: message)
        case let .success(value):
            plan = value
        }

        let result: LibraryApplyAllResult
        do {
            result = try librarySyncService.applyAll(preview: plan.preview, rootURL: plan.rootURL, settings: settings)
        } catch {
            return .failure(message: "Refresh stopped: \(error.localizedDescription)")
        }
        guard result.isPartial else {
            return .success(rootURL: plan.rootURL, previewIndex: plan.preview.index, message: plan.message)
        }
        var message = "PARTIAL: \(result.succeeded) change(s) applied, \(result.failures.count) failed"
        if let first = result.failures.first { message += " (first: \(first))" }
        if let indexError = result.indexError { message += "; the index may not match the files: \(indexError)" }
        message += ". Files were changed and nothing was rolled back; fix the cause and run Sync from files, then Refresh again."
        return .partial(rootURL: plan.rootURL, previewIndex: plan.preview.index, message: message)
    }

    /// Rebuilds the index from what is really on disk and saves it. Returns an error text, or nil.
    private func rebuildIndexFromDisk(
        libraryStore: LibraryStore,
        rootURL: URL,
        settings: LibrarySettings,
        metadataColumnOrder: [String]
    ) -> String? {
        do {
            var index = try libraryStore.syncIndexFromFilesystem(rootURL: rootURL)
            index.updatedAt = .now
            index.registryInternalPath = settings.registryInternalPath
            index.registrySourcePath = settings.registrySourcePath
            index.metadataColumnOrder = metadataColumnOrder
            return libraryStore.saveIndex(index, to: rootURL) ? nil : "the index could not be written"
        } catch {
            return error.localizedDescription
        }
    }

    private func createOutcome(
        rootURL: URL,
        preview: LibraryPreview,
        created: Int,
        planned: Int,
        failure: String?,
        indexError: String?
    ) -> LibraryCreateDrawersMutationOutcome {
        guard failure != nil || indexError != nil else {
            return .success(rootURL: rootURL, previewIndex: preview.index, createdCount: created,
                            message: "Created \(created) sample drawers.")
        }
        var message = "PARTIAL: created \(created) of \(planned) drawers"
        if let failure { message += "; stopped at \(failure)" }
        if let indexError { message += "; the index may not match the files: \(indexError)" }
        message += ". Created drawers were kept; fix the cause and run Sync from files."
        return .partial(rootURL: rootURL, previewIndex: preview.index, createdCount: created, message: message)
    }

    func createDrawersFromPreview(
        preview: LibraryPreview?,
        rootPath: String?,
        libraryStore: LibraryStore,
        settings: LibrarySettings
    ) -> LibraryCreateDrawersMutationOutcome {
        guard let preview else {
            return .failure(message: "Load the registry preview first.")
        }
        guard let rootPath else {
            return .failure(message: "Select a Library Root first.")
        }
        if libraryStore.resolveLayout(at: URL(fileURLWithPath: rootPath)).isV2 {
            return .failure(message: "In a V2 Library the Registry only pre-fills New Sample; it does not register or refresh samples.")
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        libraryStore.ensureRoot(at: rootURL)
        // An unreadable existing Library must never be treated as an empty one.
        let completeIndex: LibraryIndex
        do {
            completeIndex = try libraryStore.readOnlyCompleteIndex(rootURL: rootURL)
        } catch {
            return .failure(message: "Create stopped: \(error.localizedDescription)")
        }

        let existingSamplesByID = Dictionary(
            uniqueKeysWithValues: completeIndex.samples.map { ($0.id, $0) }
        )

        let batchesById = Dictionary(uniqueKeysWithValues: preview.index.batches.map { ($0.id, $0) })
        let creator = RegistrySampleCreator(libraryStore: libraryStore, settings: settings)
        var created = 0
        var planned = 0
        var failure: String?
        createLoop: for sample in preview.index.samples {
            guard let batch = batchesById[sample.batchId] else {
                continue
            }
            if let existing = existingSamplesByID[sample.id], existing.conflictsWithIncomingRegistrySample(sample) {
                // Skip this one sample; the rest of the run must not be blocked by it.
                if failure == nil {
                    failure = "\(sample.id): Cannot overwrite existing native sample '\(existing.displayName)'."
                }
                continue
            }
            planned += 1
            if let stored = SampleLegacyKeyMapping.findRegistryMatch(forIncomingCue: sample.legacySampleKey ?? sample.id, batchId: sample.batchId, in: completeIndex) {
                // Already stored: refresh its Registry fields under its own identity; never a second sample.
                var refreshed = sample
                refreshed.id = stored.id
                do {
                    try libraryStore.updateSample(refreshed, rootURL: rootURL)
                    created += 1
                } catch {
                    failure = "\(sample.id): \(error.localizedDescription)"
                    break
                }
                continue
            }
            switch creator.create(sample, batch: batch, rootURL: rootURL) {
            case .success:
                created += 1
            case let .failure(error):
                failure = "\(sample.id): \(error.localizedDescription)"
                break createLoop
            }
        }
        if failure != nil, created == 0 {
            return .failure(message: "Failed to create drawer for \(failure ?? "")")
        }

        // The saved index describes the files that now exist (existing content is kept).
        let indexError = rebuildIndexFromDisk(
            libraryStore: libraryStore, rootURL: rootURL, settings: settings,
            metadataColumnOrder: preview.index.metadataColumnOrder)
        return createOutcome(rootURL: rootURL, preview: preview, created: created, planned: planned,
                             failure: failure, indexError: indexError)
    }

    func createDrawersForSelection(
        preview: LibraryPreview?,
        rootPath: String?,
        batchId: String?,
        sampleId: String?,
        libraryStore: LibraryStore,
        settings: LibrarySettings
    ) -> LibraryCreateDrawersMutationOutcome {
        guard let preview else {
            return .failure(message: "Load the registry preview first.")
        }
        guard let rootPath else {
            return .failure(message: "Select a Library Root first.")
        }
        guard let batchId else {
            return .failure(message: "Select a batch or sample.")
        }

        if libraryStore.resolveLayout(at: URL(fileURLWithPath: rootPath)).isV2 {
            return .failure(message: "In a V2 Library the Registry only pre-fills New Sample; it does not register or refresh samples.")
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        libraryStore.ensureRoot(at: rootURL)
        let completeIndex: LibraryIndex
        do {
            completeIndex = try libraryStore.readOnlyCompleteIndex(rootURL: rootURL)
        } catch {
            return .failure(message: "Create stopped: \(error.localizedDescription)")
        }

        let existingSamplesByID = Dictionary(
            uniqueKeysWithValues: completeIndex.samples.map { ($0.id, $0) }
        )

        let batchesById = Dictionary(uniqueKeysWithValues: preview.index.batches.map { ($0.id, $0) })
        guard let batch = batchesById[batchId] else {
            return .failure(message: "Selected batch not found.")
        }

        let samples = preview.index.samples.filter { $0.batchId == batchId }
        let targetSamples: [LibrarySample]
        if let sampleId, let sample = samples.first(where: { $0.id == sampleId }) {
            targetSamples = [sample]
        } else {
            targetSamples = samples
        }
        guard !targetSamples.isEmpty else {
            return .failure(message: "No samples found for selection.")
        }

        let creator = RegistrySampleCreator(libraryStore: libraryStore, settings: settings)
        var createdSamples: [LibrarySample] = []
        var failure: String?
        createLoop: for sample in targetSamples {
            if let existing = existingSamplesByID[sample.id], existing.conflictsWithIncomingRegistrySample(sample) {
                // Skip this one sample; the rest of the run must not be blocked by it.
                if failure == nil {
                    failure = "\(sample.id): Cannot overwrite existing native sample '\(existing.displayName)'."
                }
                continue
            }
            if let stored = SampleLegacyKeyMapping.findRegistryMatch(forIncomingCue: sample.legacySampleKey ?? sample.id, batchId: sample.batchId, in: completeIndex) {
                var refreshed = sample
                refreshed.id = stored.id
                refreshed.sampleUID = stored.sampleUID
                do {
                    try libraryStore.updateSample(refreshed, rootURL: rootURL)
                    createdSamples.append(refreshed)
                } catch {
                    failure = "\(sample.id): \(error.localizedDescription)"
                    break
                }
                continue
            }
            switch creator.create(sample, batch: batch, rootURL: rootURL) {
            case let .success(created, _, _):
                createdSamples.append(created)
            case let .failure(error):
                failure = "\(sample.id): \(error.localizedDescription)"
                break createLoop
            }
        }
        if failure != nil, createdSamples.isEmpty {
            return .failure(message: "Failed to create drawer for \(failure ?? "")")
        }

        // Baseline was verified complete above, so merging into it cannot drop unread content.
        let baselineIndex = libraryStore.loadIndex(from: rootURL)
            ?? LibraryIndex(
                createdAt: .now,
                updatedAt: .now,
                registryInternalPath: settings.registryInternalPath,
                registrySourcePath: settings.registrySourcePath,
                metadataColumnOrder: [],
                batches: [],
                samples: []
            )
        var samplesByID = Dictionary(uniqueKeysWithValues: baselineIndex.samples.map { ($0.id, $0) })
        for sample in createdSamples {
            samplesByID[sample.id] = sample
        }

        var batchesByID = Dictionary(uniqueKeysWithValues: baselineIndex.batches.map { ($0.id, $0) })
        var mergedBatch: LibraryBatch = batchesByID[batch.id] ?? batch
        if mergedBatch.origin == nil || mergedBatch.origin?.isEmpty == true {
            mergedBatch.origin = batchesByID[batch.id]?.origin
        }
        let mergedSampleKeys = Set(mergedBatch.sampleKeys).union(createdSamples.map(\.id))
        mergedBatch.sampleKeys = mergedSampleKeys.sorted()
        mergedBatch.metadata = batch.metadata
        mergedBatch.numericTags = batch.numericTags
        mergedBatch.numericDisplay = batch.numericDisplay
        mergedBatch.sheetName = batch.sheetName
        mergedBatch.updatedAt = .now
        batchesByID[batch.id] = mergedBatch

        var index = baselineIndex
        index.updatedAt = .now
        index.registryInternalPath = settings.registryInternalPath
        index.registrySourcePath = settings.registrySourcePath
        index.metadataColumnOrder = preview.index.metadataColumnOrder
        index.samples = Array(samplesByID.values).sorted { $0.displayName < $1.displayName }
        index.batches = Array(batchesByID.values).sorted { $0.id < $1.id }
        let indexError: String? = libraryStore.saveIndex(index, to: rootURL) ? nil : "the index could not be written"

        return createOutcome(rootURL: rootURL, preview: preview, created: createdSamples.count,
                             planned: targetSamples.count, failure: failure, indexError: indexError)
    }

    func createNativeSample(
        draft: CreateNativeSampleDraft,
        rootPath: String?,
        libraryStore: LibraryStore,
        settings: LibrarySettings
    ) -> CreateNativeSampleOutcome {
        guard let rootPath, !rootPath.isEmpty else {
            return .failure(error: .missingLibraryRoot)
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        return NativeSampleCreationService().createSample(
            draft: draft,
            rootURL: rootURL,
            libraryStore: libraryStore,
            settings: settings
        )
    }

    func deleteExistingDrawer(
        batchId: String,
        rootPath: String?,
        previewIndex: LibraryIndex?,
        libraryStore: LibraryStore
    ) -> LibraryDeleteDrawerMutationOutcome {
        // Batch deletion remains closed: refuse before reading the Library or touching any file.
        return .failure(message: LibraryDrawerError.deletionDisabledMessage)
    }

    func evaluateSampleEmptyCheck(
        sample: LibrarySample,
        rootPath: String?,
        libraryStore: LibraryStore
    ) -> LibrarySampleEmptyCheckResult {
        guard let rootPath, !rootPath.isEmpty else {
            return .unreadable(reason: "Library Root is not configured.")
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        return LibrarySampleEmptyCheck().evaluate(sample: sample, rootURL: rootURL, libraryStore: libraryStore)
    }

    func moveSampleToTrash(
        sample: LibrarySample,
        rootPath: String?,
        libraryStore: LibraryStore
    ) -> Result<LibraryIndex, AppError> {
        guard let rootPath, !rootPath.isEmpty else {
            return .failure(.validation("Library Root is not configured."))
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        do {
            _ = try libraryStore.moveSampleToTrash(sample: sample, rootURL: rootURL)
            guard let index = libraryStore.loadIndex(from: rootURL) else {
                return .failure(.io("Moved sample to Trash, but failed to reload library index."))
            }
            return .success(index)
        } catch {
            return .failure(.io(error.localizedDescription))
        }
    }

    func restoreSampleFromTrash(
        sample: LibrarySample,
        rootPath: String?,
        libraryStore: LibraryStore
    ) -> Result<LibraryIndex, AppError> {
        guard let rootPath, !rootPath.isEmpty else {
            return .failure(.validation("Library Root is not configured."))
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        do {
            _ = try libraryStore.restoreSampleFromTrash(sample: sample, rootURL: rootURL)
            guard let index = libraryStore.loadIndex(from: rootURL) else {
                return .failure(.io("Restored sample from Trash, but failed to reload library index."))
            }
            return .success(index)
        } catch {
            return .failure(.io(error.localizedDescription))
        }
    }

    func permanentlyDeleteTrashedSample(
        sample: LibrarySample,
        rootPath: String?,
        libraryStore: LibraryStore
    ) -> Result<LibraryIndex, AppError> {
        guard let rootPath, !rootPath.isEmpty else {
            return .failure(.validation("Library Root is not configured."))
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        do {
            try libraryStore.permanentlyDeleteTrashedSample(sample: sample, rootURL: rootURL)
            guard let index = libraryStore.loadIndex(from: rootURL) else {
                return .failure(.io("Permanently deleted sample, but failed to reload library index."))
            }
            return .success(index)
        } catch {
            return .failure(.io(error.localizedDescription))
        }
    }

    func emptyTrash(
        samples: [LibrarySample],
        rootPath: String?,
        libraryStore: LibraryStore
    ) -> (deletedCount: Int, lastIndex: LibraryIndex?, failureMessage: String?) {
        guard let rootPath, !rootPath.isEmpty else {
            return (0, nil, "Library Root is not configured.")
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        var deletedCount = 0
        var lastIndex: LibraryIndex?
        for sample in samples {
            do {
                try libraryStore.permanentlyDeleteTrashedSample(sample: sample, rootURL: rootURL)
                deletedCount += 1
                lastIndex = libraryStore.loadIndex(from: rootURL)
            } catch {
                return (deletedCount, lastIndex, "Failed to delete '\(sample.displayName)': \(error.localizedDescription)")
            }
        }
        return (deletedCount, lastIndex, nil)
    }

    func commitMutation(
        rootURL: URL,
        previewIndex: LibraryIndex?,
        precomputedDiff: LibraryDiff?,
        precomputedReview: LibraryRefreshReview?,
        librarySyncService: LibrarySyncService
    ) throws -> LibraryCommitMutationOutcome {
        let syncedIndex = try librarySyncService.syncIndexFromFilesystem(rootURL: rootURL)
        let plan = librarySyncService.makeCommitPlan(
            syncedIndex: syncedIndex,
            previewIndex: previewIndex,
            precomputedDiff: precomputedDiff,
            precomputedReview: precomputedReview
        )
        return LibraryCommitMutationOutcome(syncedIndex: syncedIndex, plan: plan)
    }

    func prepareSyncReview(
        preview: LibraryPreview?,
        rootPath: String?,
        precomputedDiff: LibraryDiff?,
        librarySyncService: LibrarySyncService
    ) -> LibraryPrepareSyncReviewMutationOutcome {
        let result = librarySyncService.prepareLibrarySyncReview(
            preview: preview,
            rootPath: rootPath,
            precomputedDiff: precomputedDiff
        )
        switch result {
        case let .failure(message):
            return .failure(message: message)
        case let .success(plan):
            return .success(
                review: plan.review,
                diff: plan.diff,
                baselineIndex: plan.baselineIndex,
                message: plan.message,
                indicators: makeSyncChangeIndicators(review: plan.review)
            )
        }
    }

    func confirmNumericRefreshChanges(
        review: LibraryRefreshReview?,
        preview: LibraryPreview?,
        rootPath: String?,
        settings: LibrarySettings,
        libraryStore: LibraryStore
    ) -> LibraryConfirmNumericRefreshOutcome {
        guard let review else {
            return .failure(message: "No refresh review available.")
        }
        guard !review.deferredNumericChanges.isEmpty else {
            return .failure(message: "No numeric changes pending confirmation.")
        }
        guard let preview else {
            return .failure(message: "Load the registry preview first.")
        }
        guard let rootPath else {
            return .failure(message: "Select a Library Root first.")
        }

        let rootURL = URL(fileURLWithPath: rootPath)
        let baselineIndex = libraryStore.loadIndex(from: rootURL)
            ?? LibraryIndex(
                createdAt: .now,
                updatedAt: .now,
                registryInternalPath: settings.registryInternalPath,
                registrySourcePath: settings.registrySourcePath,
                metadataColumnOrder: [],
                batches: [],
                samples: []
            )
        var mergedSamplesByID = Dictionary(uniqueKeysWithValues: baselineIndex.samples.map { ($0.id, $0) })
        var mergedBatchesByID = Dictionary(uniqueKeysWithValues: baselineIndex.batches.map { ($0.id, $0) })
        let batchesByIDInPreview = Dictionary(uniqueKeysWithValues: preview.index.batches.map { ($0.id, $0) })
        var touchedBatchIDs: Set<String> = []

        var appliedChanges: [LibrarySampleChange] = []
        var skippedChanges: [LibrarySampleChange] = []
        for change in review.deferredNumericChanges {
            let sample = change.sample
            // The review was computed earlier; a native sample may have appeared since.
            if let current = mergedSamplesByID[sample.id], current.conflictsWithIncomingRegistrySample(sample) {
                skippedChanges.append(change)
                continue
            }
            mergedSamplesByID[sample.id] = sample
            do {
                try libraryStore.updateSample(sample, rootURL: rootURL)
            } catch {
                return .failure(message: "Failed to update sample \(sample.id): \(error.localizedDescription)")
            }
            touchedBatchIDs.insert(sample.batchId)
            appliedChanges.append(change)
        }

        for batchID in touchedBatchIDs {
            guard let batch = batchesByIDInPreview[batchID] else {
                continue
            }
            var batchToUpdate = batch
            if let existing = mergedBatchesByID[batchID] {
                if batchToUpdate.origin == nil || batchToUpdate.origin?.isEmpty == true {
                    batchToUpdate.origin = existing.origin
                }
                let nativeKeys = baselineIndex.samples
                    .filter { $0.batchId == batchID && $0.isNativeOrManual }
                    .map(\.id)
                batchToUpdate.sampleKeys = Set(batchToUpdate.sampleKeys).union(nativeKeys).sorted()
            }
            mergedBatchesByID[batchID] = batchToUpdate
            do {
                try libraryStore.updateBatch(batchToUpdate, rootURL: rootURL)
            } catch {
                return .failure(message: "Failed to update batch \(batchID): \(error.localizedDescription)")
            }
        }

        var mergedIndex = baselineIndex
        mergedIndex.updatedAt = .now
        mergedIndex.registryInternalPath = settings.registryInternalPath
        mergedIndex.registrySourcePath = settings.registrySourcePath
        mergedIndex.metadataColumnOrder = preview.index.metadataColumnOrder
        mergedIndex.samples = Array(mergedSamplesByID.values).sorted { $0.displayName < $1.displayName }
        mergedIndex.batches = Array(mergedBatchesByID.values).sorted { $0.id < $1.id }
        libraryStore.saveIndex(mergedIndex, to: rootURL)

        let updatedReview = LibraryRefreshReview(
            generatedAt: review.generatedAt,
            newSamples: review.newSamples,
            changedSamples: review.changedSamples,
            removedSamples: review.removedSamples,
            changedBatches: review.changedBatches,
            removedBatches: review.removedBatches,
            autoAppliedChanges: review.autoAppliedChanges + appliedChanges,
            deferredNumericChanges: skippedChanges
        )

        return .success(
            updatedReview: updatedReview,
            appliedCount: appliedChanges.count,
            lastRefreshAt: Date()
        )
    }

    func makeSyncChangeIndicators(review: LibraryRefreshReview?) -> LibrarySyncChangeIndicators {
        guard let review else {
            return LibrarySyncChangeIndicators(
                batchStatusByID: [:],
                sampleChangesByID: [:],
                batchChangesByID: [:]
            )
        }

        var batchStatus: [String: LibrarySyncBatchStatus] = [:]
        for sample in review.newSamples {
            batchStatus[sample.batchId] = .added
        }
        for change in review.changedSamples where batchStatus[change.sample.batchId] != .added {
            batchStatus[change.sample.batchId] = .changed
        }
        for sample in review.removedSamples where batchStatus[sample.batchId] != .added {
            batchStatus[sample.batchId] = .changed
        }
        for change in review.changedBatches where batchStatus[change.batch.id] != .added {
            batchStatus[change.batch.id] = .changed
        }
        for batch in review.removedBatches {
            batchStatus[batch.id] = .removed
        }

        return LibrarySyncChangeIndicators(
            batchStatusByID: batchStatus,
            sampleChangesByID: Dictionary(uniqueKeysWithValues: review.changedSamples.map { ($0.sample.id, $0.fieldChanges) }),
            batchChangesByID: Dictionary(uniqueKeysWithValues: review.changedBatches.map { ($0.batch.id, $0.fieldChanges) })
        )
    }
}
