import Foundation
import SpinLabCore

enum LibraryRefreshIncrementalMutationOutcome {
    case failure(message: String)
    case success(rootURL: URL, previewIndex: LibraryIndex, message: String)
    /// Some changes were applied and some were not (or the index could not be brought in
    /// line). Files DID change, so callers must refresh, but must not report success.
    case partial(rootURL: URL, previewIndex: LibraryIndex, message: String)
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
