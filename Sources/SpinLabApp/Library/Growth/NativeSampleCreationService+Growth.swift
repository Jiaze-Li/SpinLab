import Foundation
import SpinLabCore

/// The first Growth of a New Sample submission: one operation, parameters stored once, shared by
/// every Sample the submission creates.
struct FirstGrowthRequest: Sendable, Equatable {
    /// Stable per submission (the phone submission ID, or the form's own operation ID). The Growth ID
    /// is derived from it, so a replay after a crash finds and completes the same Growth.
    var operationID: String
    var growthTypeID: String
    var fields: [GrowthRawField]
    var origin: GrowthInputOrigin = .interactive
}

struct CreatedSamplesWithGrowth: Sendable {
    var samples: [LibrarySample]
    var batch: LibraryBatch
    var index: LibraryIndex
    /// True when nothing new was written (the whole submission had already been applied).
    var replayed: Bool
}

enum CreateSamplesWithGrowthOutcome: Sendable {
    case success(CreatedSamplesWithGrowth)
    case failure(CreateNativeSampleError)
}

extension NativeSampleCreationService {
    /// Creates one or more Samples in one Batch together with their shared first Growth as one
    /// recoverable unit (design-growth-data-contract §9.4 step 1, C4/C5/C7).
    ///
    /// - Everything is validated before the first byte is written; an invalid Growth creates nothing.
    /// - A failure after some Samples were written removes exactly the Samples (and Batch) this call
    ///   created and restores the Batch file, so no half-created Sample or half Growth remains.
    /// - If the process dies in between, a retry with the same Sample UIDs and operation ID finds the
    ///   Samples already there and completes the Growth (the Growth ID is derived from the operation).
    /// - Existing Batch: the new Samples take part only in this Growth; historical Growths and their
    ///   parameters are not copied or extended to them.
    func createSamplesWithFirstGrowth(
        drafts rawDrafts: [CreateNativeSampleDraft],
        growth: FirstGrowthRequest,
        rootURL: URL?,
        libraryStore: LibraryStore,
        settings: LibrarySettings,
        rules: GrowthRules = .builtin
    ) -> CreateSamplesWithGrowthOutcome {
        guard let rootURL else { return .failure(.missingLibraryRoot) }
        guard !rawDrafts.isEmpty else { return .failure(.invalidInput("Select at least one Sample.")) }
        guard libraryStore.resolveLayout(at: rootURL) == .v2 else {
            return .failure(.invalidInput("Growth records need a V2 Library."))
        }

        let uids = rawDrafts.map { $0.sampleUID.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard Set(uids).count == uids.count else { return .failure(.invalidInput("Sample UIDs must be distinct.")) }
        let batchIDs = Set(rawDrafts.map { $0.batchId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        guard batchIDs.count == 1 else { return .failure(.invalidInput("All Samples of one Growth must belong to one Batch.")) }

        // Validate the Growth before writing anything.
        let normalized = GrowthNormalizer.normalize(
            fields: growth.fields, growthTypeID: growth.growthTypeID, origin: growth.origin, rules: rules,
            enforceRequired: !growth.origin.isHistorical
        )
        guard normalized.isValid else { return .failure(.growthRejected(.validation(normalized.issues))) }

        // Growth parameters belong to the Growth only: nothing growth-shaped goes into Sample/Batch.
        let drafts = rawDrafts.map { draft -> CreateNativeSampleDraft in
            var copy: CreateNativeSampleDraft = draft
            copy.metadata = draft.metadata.filter { !LibraryBatch.isGrowthMetadataKey($0.key) }
            copy.numericTags = [:]
            copy.numericDisplay = [:]
            return copy
        }

        let fileManager = libraryStore.fileManager
        let completeIndex: LibraryIndex
        do { completeIndex = try libraryStore.readOnlyCompleteIndex(rootURL: rootURL) }
        catch { return .failure(.unreadableLibrary(error.localizedDescription)) }

        let inputBatch = drafts[0].batchId.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalBatchID = completeIndex.batches.first { $0.id.caseInsensitiveCompare(inputBatch) == .orderedSame }?.id ?? inputBatch
        let batchDirectory = libraryStore.v2BatchDirectoryURL(rootURL, batchID: canonicalBatchID)
        let batchExistedBefore = fileManager.fileExists(atPath: batchDirectory.path)
        let indexURL = libraryStore.indexFileURL(rootURL)
        let originalIndexData: Data?
        do {
            originalIndexData = try Data(contentsOf: indexURL)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            originalIndexData = nil
        } catch {
            return .failure(.unreadableLibrary("Could not read library index before sample creation: \(error.localizedDescription)"))
        }
        let preexisting = Set(completeIndex.samples.compactMap { sample in uids.first { $0 == sample.id || $0 == sample.sampleUID } })

        var created: [String] = []
        var samples: [LibrarySample] = []
        var latestBatch: LibraryBatch?
        var batchChange: BatchRecordChange?
        var addedGrowthID: String?
        func noteBatchChange(_ change: BatchRecordChange) { batchChange = batchChange?.followed(by: change) ?? change }

        func rollback() -> [String] {
            var failures: [String] = []
            for uid in created {
                let dir = libraryStore.v2SampleDirectoryURL(rootURL, sampleUID: uid)
                guard libraryStore.isPathContained(dir, within: rootURL) else { failures.append("Refused to remove \(uid) outside the Library."); continue }
                if fileManager.fileExists(atPath: dir.path) {
                    do { try libraryStore.sampleRecords.remove(at: dir) } catch { failures.append("Could not remove Sample \(uid): \(error.localizedDescription)") }
                }
                libraryStore.invalidateNodeCache(at: dir)
            }
            do {
                if let batchChange, try !libraryStore.batchRecords.undo(batchChange, in: batchDirectory), let addedGrowthID {
                    // Somebody else saved this Batch since: keep theirs, take back only this Growth.
                    try libraryStore.growth.removeGrowthOfFailedCreation(addedGrowthID, batchID: canonicalBatchID, rootURL: rootURL)
                }
                if !batchExistedBefore { try libraryStore.batchRecords.removeEmptyFolder(batchDirectory) }
            } catch { failures.append("Could not restore Batch \(canonicalBatchID): \(error.localizedDescription)") }
            libraryStore.invalidateNodeCache(at: batchDirectory)
            libraryStore.invalidateNodeCache(at: batchDirectory.deletingLastPathComponent())
            if let originalIndexData {
                do { try AtomicFileWriter.writeInExistingDirectory(originalIndexData, to: indexURL) } catch { failures.append("Could not restore the index: \(error.localizedDescription)") }
            } else if fileManager.fileExists(atPath: indexURL.path) {
                do { try fileManager.removeItem(at: indexURL) } catch { failures.append("Could not remove created index: \(error.localizedDescription)") }
            }
            libraryStore.invalidateNodeCache(at: libraryStore.indexDirectoryURL(rootURL))
            return failures
        }

        func fail(_ error: CreateNativeSampleError) -> CreateSamplesWithGrowthOutcome {
            let failures = rollback()
            if !failures.isEmpty { return .failure(.rollbackFailed(primaryError: error.localizedDescription, rollbackErrors: failures)) }
            return .failure(error)
        }

        for draft in drafts {
            switch createSample(draft: draft, rootURL: rootURL, libraryStore: libraryStore, settings: settings, batchChanged: noteBatchChange) {
            case let .success(sample, batch, _):
                if !preexisting.contains(draft.sampleUID) { created.append(draft.sampleUID) }
                samples.append(sample)
                latestBatch = batch
            case let .failure(error):
                return fail(error)
            }
        }

        let receipt: GrowthCommitReceipt
        do {
            receipt = try libraryStore.growth.commitGrowthAppend(
                GrowthAppendSubmission(operationID: growth.operationID, batchID: canonicalBatchID, growthTypeID: growth.growthTypeID,
                                       fields: growth.fields, sampleUIDs: uids, origin: growth.origin, orderCheck: .acknowledged),
                rootURL: rootURL, rules: rules, batchChanged: noteBatchChange)
            if !receipt.replayed { addedGrowthID = receipt.growth.id }
        } catch let error as GrowthCommitError {
            return fail(.growthRejected(error))
        } catch {
            return fail(.writeFailed(error.localizedDescription))
        }

        let scan = libraryStore.scanIndexFromFilesystem(rootURL: rootURL)
        guard scan.rootExists, scan.issues.isEmpty else {
            return fail(.indexSyncFailed(scan.issues.joined(separator: "; ")))
        }
        var finalIndex = scan.index
        finalIndex.updatedAt = Date()
        guard libraryStore.saveIndex(finalIndex, to: rootURL) else { return fail(.indexSyncFailed("The index could not be written.")) }

        let batch = latestBatch ?? LibraryBatch(id: canonicalBatchID, displayName: canonicalBatchID, sheetName: "", metadata: [:], numericTags: [:],
                                                numericDisplay: [:], sampleKeys: [], updatedAt: Date(), origin: "native")
        return .success(CreatedSamplesWithGrowth(samples: samples, batch: batch, index: finalIndex,
                                                 replayed: receipt.replayed && created.isEmpty))
    }
}
