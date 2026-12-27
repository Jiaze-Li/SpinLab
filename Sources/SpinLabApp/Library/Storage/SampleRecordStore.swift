import Foundation
import SpinLabCore

/// A Sample's stored record (`sample.json`) is the only authority of that Sample. This file is its only owner:
/// where the file is, how it is read, and how it changes (`scripts/check_sample_edit_entry.py` refuses any other).
///
/// A caller never hands over a whole Sample to be stored. It says what to change, and the change is made to
/// the record as it is on disk at that moment, so a field the caller does not touch cannot be lost.
enum SampleRecordError: LocalizedError, Equatable {
    case missing(path: String)
    case unreadable(path: String, reason: String)
    case alreadyExists(path: String)

    var errorDescription: String? {
        switch self {
        case let .missing(path): return "The Sample record does not exist at '\(path)'."
        case let .unreadable(path, reason): return "The Sample record at '\(path)' cannot be read: \(reason)"
        case let .alreadyExists(path): return "A Sample record already exists at '\(path)', so it was not replaced."
        }
    }
}

struct SampleRecordStore {
    /// One lock for every change to a Sample or Batch record. Taken after `LibraryAssetService.commitLock`
    /// when both are needed, never before it. Not recursive: a change inside a change would lose the inner one.
    static let lock = NSLock()

    let library: LibraryStore

    /// Private on purpose: code that cannot locate the file cannot write it.
    private func url(in sampleURL: URL) -> URL { sampleURL.appending(path: "sample.json") }

    /// The record as it is on disk now, never from the cache. Missing and unreadable are different errors.
    func read(in sampleURL: URL) throws -> LibrarySample {
        let url = url(in: sampleURL)
        guard library.fileManager.fileExists(atPath: url.path) else { throw SampleRecordError.missing(path: url.path) }
        do { return try Self.decode(Data(contentsOf: url)) } catch {
            throw SampleRecordError.unreadable(path: url.path, reason: error.localizedDescription)
        }
    }

    /// For lists and scans: the record if it can be read, reused while the file is unchanged. Never decide a
    /// write from it; `change` hands over the current record.
    func listed(in sampleURL: URL) -> LibrarySample? {
        let url = url(in: sampleURL)
        guard let modified = library.modificationDate(of: url) else { return nil }
        if let cached = library.decodedSampleCache[url.path], cached.modificationDate == modified { return cached.sample }
        var sample: LibrarySample?
        do { sample = try Self.decode(Data(contentsOf: url)) } catch {
            library.logger.error(.library, "Failed to read sample JSON", metadata: [
                "path": url.path, "reason": error.localizedDescription
            ])
        }
        library.decodedSampleCache[url.path] = .init(modificationDate: modified, sample: sample)
        return sample
    }

    func exists(in sampleURL: URL) -> Bool { library.fileManager.fileExists(atPath: url(in: sampleURL).path) }

    /// Whether a file found while walking a Sample's folder is its record.
    static func isRecord(fileName: String) -> Bool { fileName == "sample.json" }

    /// Copies the record byte for byte into `folder` and checks the copy.
    func backUp(in sampleURL: URL, to folder: URL) throws {
        let (source, copy) = (url(in: sampleURL), url(in: folder))
        try library.fileManager.copyItem(at: source, to: copy)
        guard library.fileManager.contentsEqual(atPath: source.path, andPath: copy.path) else {
            throw SampleRecordError.unreadable(path: copy.path, reason: "the backup copy does not match")
        }
    }

    /// The only way to change a stored Sample. `change` checks and edits the current record; if it throws, or
    /// changes nothing, nothing is written. Returns the record as it is on disk afterwards.
    /// `change` must not take other locks.
    @discardableResult
    func change(in sampleURL: URL, _ change: (inout LibrarySample) throws -> Void) throws -> LibrarySample {
        try Self.lock.withLock {
            try LibraryWriteLease.shared.ensureWritable(url(in: sampleURL))
            let current = try read(in: sampleURL)
            var changed = current
            try change(&changed)
            return changed == current ? current : try store(changed, in: sampleURL)
        }
    }

    /// The only way to add one. An existing file, readable or not, is never replaced.
    func create(_ sample: LibrarySample, in sampleURL: URL) throws {
        try Self.lock.withLock {
            let url = url(in: sampleURL)
            try LibraryWriteLease.shared.ensureWritable(url)
            guard !library.fileManager.fileExists(atPath: url.path) else { throw SampleRecordError.alreadyExists(path: url.path) }
            _ = try store(sample, in: sampleURL)
        }
    }

    /// Removes the Sample's folder. Under the same lock, so a change in progress cannot bring it back.
    func remove(at sampleURL: URL) throws {
        try Self.lock.withLock {
            try LibraryWriteLease.shared.ensureWritable(sampleURL)
            if library.fileManager.fileExists(atPath: sampleURL.path) { try library.fileManager.removeItem(at: sampleURL) }
            library.invalidateNodeCache(at: sampleURL)
        }
    }

    /// Never creates the folder: a Sample that is gone stays gone.
    private func store(_ sample: LibrarySample, in sampleURL: URL) throws -> LibrarySample {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(sample)
        try data.write(to: url(in: sampleURL), options: .atomic)
        library.invalidateNodeCache(at: sampleURL)
        library.invalidateNodeCache(at: sampleURL.deletingLastPathComponent())
        return try Self.decode(data)
    }

    private static func decode(_ data: Data) throws -> LibrarySample {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LibrarySample.self, from: data)
    }
}

extension LibraryStore {
    var sampleRecords: SampleRecordStore { SampleRecordStore(library: self) }
}
