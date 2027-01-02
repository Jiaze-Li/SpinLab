import Foundation
import SpinLabCore

enum LibraryDrawerError: LocalizedError, Equatable {
    case sampleNotFound(sampleId: String, path: String)
    case growthContractBatchRejectsLegacyWrite(batchId: String)

    /// Shown whenever a batch delete is refused. Batch deletion remains closed.
    static let deletionDisabledMessage = "删除功能暂未开放"

    var errorDescription: String? {
        switch self {
        case let .growthContractBatchRejectsLegacyWrite(batchId):
            return "Batch '\(batchId)' keeps its growth parameters in Growth records; the old Batch-level growth fields can no longer be written."
        case let .sampleNotFound(sampleId, path):
            return "Sample '\(sampleId)' was not found on disk at '\(path)'."
        }
    }
}

extension LibraryStore {
    /// `batchChanged` receives what was done to the Batch record as soon as it is done, so the caller can take it
    /// back if this call or a later step fails.
    func createDrawer(for sample: LibrarySample, batch: LibraryBatch, rootURL: URL,
                      batchChanged: (BatchRecordChange) -> Void = { _ in }) throws {
        try ensureRootDirectories(at: rootURL)
        let batchURL = resolvedBatchDirectoryURL(rootURL, batchID: batch.id)
        let sampleURL = drawerRootURL(for: sample, rootURL: rootURL)
        guard !sampleRecords.exists(in: sampleURL) else { throw SampleRecordError.alreadyExists(path: sampleURL.path) }
        try fileManager.createDirectory(at: batchURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: sampleURL, withIntermediateDirectories: true)

        let sampleToWrite = sample.strippingBatchGrowthParameters()

        batchChanged(try batchRecords.save(in: batchURL) { existing in
            // Adding a Sample changes nothing else about a Batch that is already there.
            var saved = existing ?? batch
            saved.updatedAt = batch.updatedAt
            return saved
        }.change)
        try sampleRecords.create(sampleToWrite, in: sampleURL)
        invalidateNodeCache(at: sampleURL)
        invalidateNodeCache(at: batchURL)
        invalidateNodeCache(at: batchURL.deletingLastPathComponent())
        invalidateNodeCache(at: recordsDirectoryURL(rootURL))
    }

    /// Returns what the user should know although the Sample is saved: its history could not be written (also logged).
    @discardableResult
    func updateSample(_ sample: LibrarySample, rootURL: URL, changeSource: String = "system_update") throws -> String? {
        try LibraryLayoutRouter.requireSupportedRoot(rootURL)
        let sampleURL = drawerRootURL(for: sample, rootURL: rootURL)
        try LibraryWriteLease.shared.ensureWritable(sampleURL)
        var previous: LibrarySample?
        let sampleToWrite = try sampleRecords.change(in: sampleURL) { disk in
            previous = disk
            disk.takeMetadata(from: sample.strippingBatchGrowthParameters())
        }
        let warning = previous.flatMap {
            changeLogs.recordSampleChange(from: $0, to: sampleToWrite, source: changeSource, sampleURL: sampleURL, rootURL: rootURL)
        }
        invalidateNodeCache(at: sampleURL)
        invalidateNodeCache(at: sampleURL.deletingLastPathComponent())
        return warning
    }

    @discardableResult
    func moveSampleToTrash(sample: LibrarySample, rootURL: URL, now: Date = Date()) throws -> LibrarySample {
        // Same critical section as formal asset commits, so a Plot publish and a Trash move/restore
        // cannot interleave between the publish's ownership check and its commit (Task 6 design D).
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        try LibraryLayoutRouter.requireSupportedRoot(rootURL)
        let sampleURL = drawerRootURL(for: sample, rootURL: rootURL)
        guard sampleRecords.exists(in: sampleURL) else {
            throw LibraryDrawerError.sampleNotFound(sampleId: sample.id, path: sampleURL.path)
        }
        let diskSample = try sampleRecords.change(in: sampleURL) { disk in
            if disk.deletedAt == nil { disk.deletedAt = now }
            disk.updatedAt = now
        }
        _ = try syncIndexFromFilesystem(rootURL: rootURL)
        return diskSample
    }

    @discardableResult
    func restoreSampleFromTrash(sample: LibrarySample, rootURL: URL, now: Date = Date()) throws -> LibrarySample {
        // Same critical section as formal asset commits, so a Plot publish and a Trash move/restore
        // cannot interleave between the publish's ownership check and its commit (Task 6 design D).
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        try LibraryLayoutRouter.requireSupportedRoot(rootURL)
        let sampleURL = drawerRootURL(for: sample, rootURL: rootURL)
        guard sampleRecords.exists(in: sampleURL) else {
            throw LibraryDrawerError.sampleNotFound(sampleId: sample.id, path: sampleURL.path)
        }
        let diskSample = try sampleRecords.change(in: sampleURL) { disk in
            disk.deletedAt = nil
            disk.updatedAt = now
        }
        _ = try syncIndexFromFilesystem(rootURL: rootURL)
        return diskSample
    }

    func drawerRootURL(for sample: LibrarySample, rootURL: URL) -> URL {
        let uid = (sample.sampleUID?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? sample.id
        return v2SampleDirectoryURL(rootURL, sampleUID: uid)
    }

    func writeJSONChecked<T: Encodable>(_ value: T, to url: URL) throws {
        try LibraryWriteLease.shared.ensureWritable(url)
        let encoder = LibraryJSON.encoder()
        try AtomicFileWriter.writeInExistingDirectory(encoder.encode(value), to: url)
    }
}
