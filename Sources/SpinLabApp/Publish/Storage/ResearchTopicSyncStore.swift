import Darwin
import Foundation
import SpinLabCore

/// Lasting per-topic sync state stored in SpinLab's own data folder (`research-publish/sync-state.json`),
/// isolated in isolated launches. Uses an exclusive `flock` per read-modify-write so concurrent
/// processes (`SpinLab`, `--background-intake`, `topics publish`) never overwrite each other.
struct ResearchTopicSyncStore {
    static let schemaName = "spinlab.research-sync-state/v1"

    struct File: Codable, Equatable, Sendable {
        var schema: String = ResearchTopicSyncStore.schemaName
        var topics: [String: ResearchTopicSyncRecord] = [:]
    }

    let directory: URL
    var fileManager: FileManager = .default

    var fileURL: URL { directory.appending(path: "sync-state.json") }
    var lockURL: URL { directory.appending(path: "sync-state.lock") }

    func loadAll() throws -> [String: ResearchTopicSyncRecord] {
        try withLock {
            try loadUnlocked().topics
        }
    }

    func record(for topicID: String) throws -> ResearchTopicSyncRecord? {
        try loadAll()[topicID]
    }

    func pendingTopics(for libraryID: String?) throws -> [ResearchTopicSyncRecord] {
        let all = try loadAll().values
        return all.filter { record in
            guard record.syncState == .syncPending || (record.syncState == .pushed && record.pendingUpdateID != nil) else { return false }
            if let libraryID, !libraryID.isEmpty {
                return record.libraryID == libraryID
            }
            return true
        }.sorted { $0.topicID < $1.topicID }
    }

    @discardableResult
    func update(
        topicID: String,
        libraryID: String,
        initialUpdateID: String,
        mutate: (inout ResearchTopicSyncRecord) -> Void
    ) throws -> ResearchTopicSyncRecord {
        try withLock {
            var file = try loadUnlocked()
            var record = file.topics[topicID] ?? ResearchTopicSyncRecord(
                topicID: topicID,
                libraryID: libraryID,
                latestUpdateID: initialUpdateID,
                syncState: .savedHere
            )
            if record.libraryID.isEmpty, !libraryID.isEmpty {
                record.libraryID = libraryID
            }
            mutate(&record)
            file.topics[topicID] = record
            let encoder = ResearchTopicStore.makeEncoder()
            try encoder.encode(file).write(to: fileURL, options: .atomic)
            return record
        }
    }

    private func loadUnlocked() throws -> File {
        guard fileManager.fileExists(atPath: fileURL.path) else { return File() }
        let data = try Data(contentsOf: fileURL)
        let decoded = try JSONDecoder().decode(File.self, from: data)
        guard decoded.schema == Self.schemaName else {
            throw AppError.validation("The research sync state is not a \(Self.schemaName) record.")
        }
        return decoded
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw AppError.state("Could not open research sync state lock: \(String(cString: strerror(errno)))")
        }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        if flock(fd, LOCK_EX) != 0 {
            throw AppError.state("Could not lock research sync state: \(String(cString: strerror(errno)))")
        }
        return try body()
    }
}
