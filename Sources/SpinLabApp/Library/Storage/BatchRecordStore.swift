import Foundation
import SpinLabCore

/// A Batch's stored record (`batch.json`) is the only authority of that Batch and its Growths. This file is its
/// only owner, as `SampleRecordStore` is for Samples (`scripts/check_sample_edit_entry.py` refuses any other).
/// Both records change under the same lock, `SampleRecordStore.lock`.
enum BatchRecordError: LocalizedError, Equatable {
    case missing(path: String)
    case unreadable(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case let .missing(path): return "The Batch record does not exist at '\(path)'."
        case let .unreadable(path, reason): return "The Batch record at '\(path)' cannot be read, so it was not changed: \(reason)"
        }
    }
}

/// What one operation did to a Batch record, kept so that a failed operation can take it back.
struct BatchRecordChange {
    /// `nil`: there was no record.
    fileprivate let before: Data?
    /// `nil`: somebody else saved in between, so the old bytes can no longer be put back.
    fileprivate let after: Data?

    /// This change and a later one of the same operation, as one.
    func followed(by next: BatchRecordChange) -> BatchRecordChange {
        BatchRecordChange(before: before, after: after != nil && next.before == after ? next.after : nil)
    }
}

struct BatchRecordStore {
    let library: LibraryStore

    private static let recordName = "batch.json"

    static func isRecord(fileName: String) -> Bool { fileName == recordName }

    /// Private on purpose: code that cannot locate the file cannot write it.
    private func url(in batchURL: URL) -> URL { batchURL.appending(path: Self.recordName) }

    func exists(in batchURL: URL) -> Bool { library.fileManager.fileExists(atPath: url(in: batchURL).path) }

    /// The record as it is on disk now, never from the cache. Missing and unreadable are different errors.
    func read(in batchURL: URL) throws -> LibraryBatch {
        try decode(try existingBytes(in: batchURL), in: batchURL)
    }

    /// Every stored field, including those `LibraryBatch` does not know.
    func fields(in batchURL: URL) throws -> [String: Any] {
        try fields(try existingBytes(in: batchURL), in: batchURL)
    }

    /// For lists and scans: the record if it can be read, reused while the file is unchanged. Never decide a
    /// write from it; `save` and `changeFields` hand over the current record.
    func listed(in batchURL: URL) -> LibraryBatch? {
        let path = url(in: batchURL).path
        guard let modified = library.modificationDate(of: url(in: batchURL)) else { return nil }
        if let cached = library.decodedBatchCache[path], cached.modificationDate == modified { return cached.batch }
        var batch: LibraryBatch?
        do { batch = try read(in: batchURL) } catch {
            library.logger.error(.library, "Failed to read batch JSON", metadata: ["path": path, "reason": error.localizedDescription])
        }
        library.decodedBatchCache[path] = .init(modificationDate: modified, batch: batch)
        return batch
    }

    /// Adds the record or changes its `LibraryBatch` fields. `build` gets the current record (`nil`: there is
    /// none) and must not take other locks. Fields `LibraryBatch` does not know, the Growths among them, are kept.
    @discardableResult
    func save(in batchURL: URL, _ build: (LibraryBatch?) throws -> LibraryBatch) throws -> (batch: LibraryBatch, change: BatchRecordChange) {
        var saved: LibraryBatch?
        let change = try replace(in: batchURL) { bytes in
            let batch = try build(try bytes.map { try decode($0, in: batchURL) })
            saved = batch
            let encoder = LibraryJSON.encoder()
            let typed = try encoder.encode(batch)
            var payload = try fields(typed, in: batchURL)
            // V2 finds a Batch's Samples by their `batchId`; the list is not stored twice.
            let isV2 = Self.isV2(batchURL)
            if isV2 { payload["sampleKeys"] = nil }
            guard let bytes else { return isV2 ? try Self.encode(payload) : typed }
            let current = try fields(bytes, in: batchURL)
            try LibraryStore.refuseBatchLevelGrowth(payload, over: current, batchID: batch.id)
            let merged = current.merging(payload) { _, new in new }
            if NSDictionary(dictionary: merged).isEqual(to: current) { return nil }
            return !isV2 && merged.count == payload.count ? typed : try Self.encode(merged)
        }
        guard let saved else { throw BatchRecordError.missing(path: url(in: batchURL).path) }
        return (saved, change)
    }

    /// Changes the `LibraryBatch` fields of a record that must exist.
    func change(in batchURL: URL, _ change: (inout LibraryBatch) throws -> Void) throws {
        try save(in: batchURL) { existing in
            guard var batch = existing else { throw BatchRecordError.missing(path: url(in: batchURL).path) }
            try change(&batch)
            return batch
        }
    }

    /// Changes stored fields that `LibraryBatch` does not know. If `change` throws, or changes nothing, nothing is
    /// written. `change` must not take other locks.
    func changeFields<T>(in batchURL: URL, _ change: (inout [String: Any]) throws -> T) throws -> (result: T, change: BatchRecordChange) {
        var result: T?
        let done = try replace(in: batchURL) { bytes in
            guard let bytes else { throw BatchRecordError.missing(path: url(in: batchURL).path) }
            let current = try fields(bytes, in: batchURL)
            var changed = current
            result = try change(&changed)
            return NSDictionary(dictionary: changed).isEqual(to: current) ? nil : try Self.encode(changed)
        }
        return (result!, done)
    }

    /// Puts back what was there before `change`, but only while the record is still exactly what that change
    /// left. `false`: somebody else has saved since, and their record is untouched.
    func undo(_ change: BatchRecordChange, in batchURL: URL) throws -> Bool {
        try SampleRecordStore.lock.withLock {
            let url = url(in: batchURL)
            guard let after = change.after, try bytes(in: batchURL) == after else { return false }
            guard change.before != after else { return true }
            try LibraryWriteLease.shared.ensureWritable(url)
            if let before = change.before {
                try AtomicFileWriter.writeInExistingDirectory(before, to: url)
            } else {
                try library.fileManager.removeItem(at: url)
            }
            library.invalidateNodeCache(at: batchURL)
            return true
        }
    }

    /// Removes the folder a failed creation made, unless something is in it.
    func removeEmptyFolder(_ batchURL: URL) throws {
        try SampleRecordStore.lock.withLock {
            try LibraryWriteLease.shared.ensureWritable(batchURL)
            guard library.fileManager.fileExists(atPath: batchURL.path),
                  try library.fileManager.contentsOfDirectory(atPath: batchURL.path).isEmpty else { return }
            try library.fileManager.removeItem(at: batchURL)
            library.invalidateNodeCache(at: batchURL)
        }
    }

    /// The only write. `next` gets the current bytes and returns the new ones, or `nil` to leave the file alone.
    private func replace(in batchURL: URL, _ next: (Data?) throws -> Data?) throws -> BatchRecordChange {
        try SampleRecordStore.lock.withLock {
            let url = url(in: batchURL)
            try LibraryWriteLease.shared.ensureWritable(url)
            let before = try bytes(in: batchURL)
            guard let after = try next(before) else { return BatchRecordChange(before: before, after: before) }
            try AtomicFileWriter.writeInExistingDirectory(after, to: url)
            library.invalidateNodeCache(at: batchURL)
            library.invalidateNodeCache(at: batchURL.deletingLastPathComponent())
            return BatchRecordChange(before: before, after: after)
        }
    }

    /// `nil`: there is no file. A file that is there but cannot be read is an error, never "no file".
    private func bytes(in batchURL: URL) throws -> Data? {
        let url = url(in: batchURL)
        guard library.fileManager.fileExists(atPath: url.path) else { return nil }
        do { return try Data(contentsOf: url) } catch {
            throw BatchRecordError.unreadable(path: url.path, reason: error.localizedDescription)
        }
    }

    private func existingBytes(in batchURL: URL) throws -> Data {
        guard let bytes = try bytes(in: batchURL) else { throw BatchRecordError.missing(path: url(in: batchURL).path) }
        return bytes
    }

    private func decode(_ data: Data, in batchURL: URL) throws -> LibraryBatch {
        let decoder = LibraryJSON.decoder()
        do { return try decoder.decode(LibraryBatch.self, from: data) } catch {
            throw BatchRecordError.unreadable(path: url(in: batchURL).path, reason: error.localizedDescription)
        }
    }

    private func fields(_ data: Data, in batchURL: URL) throws -> [String: Any] {
        let path = url(in: batchURL).path
        let object: Any
        do { object = try JSONSerialization.jsonObject(with: data) } catch {
            throw BatchRecordError.unreadable(path: path, reason: error.localizedDescription)
        }
        guard let fields = object as? [String: Any] else { throw BatchRecordError.unreadable(path: path, reason: "it is not a JSON object") }
        return fields
    }

    private static func encode(_ fields: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func isV2(_ batchURL: URL) -> Bool {
        let parent = batchURL.deletingLastPathComponent()
        return parent.lastPathComponent == "batches" && parent.deletingLastPathComponent().lastPathComponent == "records"
    }
}

extension LibraryStore {
    var batchRecords: BatchRecordStore { BatchRecordStore(library: self) }
}
