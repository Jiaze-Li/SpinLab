import Darwin
import Foundation
import SpinLabCore

/// One definition of research topic sync state, shared by `topics submit`, `topics publish`,
/// background recovery, #711, and the Publish page (#710).
///
/// - `savedHere`: saved in the Library here and kept local (explicitly `localOnly`, no matching
///   authorization, or held back by an earlier local-only update).
/// - `syncPending`: saved in the Library and queued/waiting to sync or recover.
/// - `pushed`: committed and pushed to the authorized remote; online data is not yet confirmed.
/// - `onlineDataMatches`: the site serves this update's `update.json` matching its SHA-256 (what
///   `pageVerified` in `topics publish` / `topics submit` means today).
/// - `pageReadable`: the published topic/update page and its key figures are verified readable online
///   (`pageReadableVerified == true`).
enum ResearchSyncState: String, Codable, Equatable, Sendable {
    case savedHere
    case syncPending
    case pushed
    case onlineDataMatches
    case pageReadable
}

struct ResearchTopicSyncRecord: Codable, Equatable, Sendable {
    var topicID: String
    var libraryID: String
    var latestUpdateID: String
    var syncState: ResearchSyncState
    /// Structured reason when `syncState == .savedHere`, so callers do not match words in `lastError`.
    var holdReason: ResearchSyncHoldReason? = nil
    /// `true` once the rendered topic/update page and key figures are verified readable online (#711).
    var pageReadableVerified: Bool = false
    /// Tri-state result from #725 (`"readable"`, `"notReadable"`, `"notVerified"`).
    /// Optional so older `sync-state.json` records decode cleanly.
    var pageReadableStatus: String? = nil
    var pendingUpdateID: String?
    var syncedUpdateID: String?
    /// Updates kept local (`localOnly: true` or saved without matching authorization) that must
    /// never be carried out silently by a later publish of the same topic.
    var heldLocalUpdateIDs: [String] = []
    /// Updates explicitly recorded as eligible to sync (#716).
    var eligibleUpdateIDs: [String] = []
    /// Updates explicitly released by a person in SpinLab's Publish page (#710, #724).
    /// Optional so existing `sync-state.json` records decode cleanly.
    var releasedUpdateIDs: [String]? = nil
    var lastError: String?
    var lastAttemptAt: String?
    var syncedAt: String?
    var topicLink: String?
    var updateLink: String?
    /// The target that `syncState`, the verification, `syncedAt` and the links are about (#742).
    /// Optional so older records decode; a record without one is not verified for any known target.
    var target: ResearchSyncTarget? = nil

    /// Points the record at `newTarget`. What was verified for another (or an unknown) target does not carry over.
    mutating func setTarget(_ newTarget: ResearchSyncTarget) {
        guard target != newTarget else { return }
        target = newTarget
        pageReadableVerified = false
        pageReadableStatus = nil
        syncedAt = nil
        topicLink = nil
        updateLink = nil
    }

    /// Whether this record holds a completed check that another run stored after `start` was read, and `result` of the
    /// same update at the same target sent nothing new and could not finish its own check: that says nothing about the
    /// page, so it must not replace the completed one (#776).
    func outranks(_ result: ResearchPublishResult, startedFrom start: ResearchTopicSyncRecord, updateID: String, at checked: ResearchSyncTarget?) -> Bool {
        self != start && syncState == .pageReadable && pageReadableVerified
            && latestUpdateID == updateID && syncedUpdateID == updateID && target != nil && target == checked
            && ["pushed", "pageVerified"].contains(result.state) && result.changed != true
            && result.pageReadable != "readable" && result.pageReadable != "notReadable" && result.accessDenied != true
    }

    var releasedUpdateIDSet: Set<String> { Set(releasedUpdateIDs ?? []) }
}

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
