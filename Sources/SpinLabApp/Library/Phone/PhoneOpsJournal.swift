import Foundation
import SpinLabCore

struct PhoneOpJournalEntry: Codable, Equatable, Sendable {
    var operationId: String
    var operationHash: String
    var kind: String
    var status: String
    var reasonCode: String?
    var message: String?
    var recordedAt: String
    var cloudAckedAt: String?

    var isTerminal: Bool {
        status == "applied" || status == "rejected" || status == "discarded"
    }
}

struct PhoneOpsJournalFile: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var entries: [String: PhoneOpJournalEntry]

    static let empty = PhoneOpsJournalFile(schemaVersion: 1, entries: [:])
}

enum PhoneOpsJournalError: LocalizedError, Equatable {
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case let .unreadable(reason):
            return "Could not read '_spinlab/phone_ops_log.json': \(reason)"
        }
    }
}

/// Permanent compact operation identity journal (`_spinlab/phone_ops_log.json`).
/// Records terminal outcomes before cloud ACK so crashes or post-retention replays never re-apply or lose state.
/// Entries are retained permanently (never evicted by count or age).
enum PhoneOpsJournal {
    static let relativePath = "_spinlab/phone_ops_log.json"

    static func fileURL(rootURL: URL) -> URL {
        rootURL.appending(path: relativePath)
    }

    static func load(rootURL: URL) throws -> PhoneOpsJournalFile {
        let url = fileURL(rootURL: rootURL)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .empty
        }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(PhoneOpsJournalFile.self, from: data)
            guard decoded.schemaVersion == 1 else {
                throw PhoneOpsJournalError.unreadable("unsupported schemaVersion \(decoded.schemaVersion)")
            }
            return decoded
        } catch let error as PhoneOpsJournalError {
            throw error
        } catch {
            throw PhoneOpsJournalError.unreadable(error.localizedDescription)
        }
    }

    static func recordOutcome(
        rootURL: URL,
        entry: PhoneOpJournalEntry,
        libraryStore: LibraryStore
    ) throws {
        let url = fileURL(rootURL: rootURL)
        try LibraryWriteLease.shared.ensureWritable(url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var journal = try load(rootURL: rootURL)
        if let existing = journal.entries[entry.operationId], existing.isTerminal, existing.status == entry.status {
            var updated = existing
            if updated.cloudAckedAt == nil, let acked = entry.cloudAckedAt {
                updated.cloudAckedAt = acked
            }
            journal.entries[entry.operationId] = updated
        } else {
            journal.entries[entry.operationId] = entry
        }
        try libraryStore.writeJSONChecked(journal, to: url)
    }

    static func markCloudAcked(
        rootURL: URL,
        operationId: String,
        ackedAt: String,
        libraryStore: LibraryStore
    ) throws {
        let url = fileURL(rootURL: rootURL)
        try LibraryWriteLease.shared.ensureWritable(url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var journal = try load(rootURL: rootURL)
        guard var existing = journal.entries[operationId] else { return }
        if existing.cloudAckedAt == nil {
            existing.cloudAckedAt = ackedAt
            journal.entries[operationId] = existing
            try libraryStore.writeJSONChecked(journal, to: url)
        }
    }
}
