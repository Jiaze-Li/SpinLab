import CryptoKit
import Foundation
import SpinLabCore

enum LibraryNoteError: LocalizedError, Equatable {
    case sampleUnreadable(String)
    case sampleInTrash
    case staleNotes(currentNotes: String, currentHash: String)
    case phoneOperationHashMismatch

    var errorDescription: String? {
        switch self {
        case let .sampleUnreadable(reason):
            return "Sample record could not be read: \(reason)"
        case .sampleInTrash:
            return "Notes cannot be changed while the Sample is in Trash."
        case .staleNotes:
            return "This Sample's Note was changed elsewhere. Reload to inspect the latest text."
        case .phoneOperationHashMismatch:
            return "This operation ID was already applied with different content."
        }
    }
}

/// Formal single-authority service for reading/hash-checking/updating `sample.json.notes`
/// under `LibraryWriteLease` with atomic `appliedPhoneOps` persistence.
struct LibraryNoteService {
    private static let writeSerialisation = NSLock()
    let libraryStore: LibraryStore

    init(libraryStore: LibraryStore) {
        self.libraryStore = libraryStore
    }

    static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    static func notesHash(for text: String) -> String {
        let normalized = normalize(text)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return "sha256:" + digest.map { String(format: "%02x", $0) }.joined()
    }

    static func resolvedNotes(for sample: LibrarySample) -> String {
        normalize(sample.initialDisplayNotes)
    }

    @discardableResult
    func setNote(
        sample: LibrarySample,
        newNotes: String,
        expectedNotesHash: String?,
        now: Date = Date(),
        rootURL: URL,
        phoneOp: AppliedPhoneOperation? = nil
    ) throws -> LibrarySample {
        Self.writeSerialisation.lock()
        defer { Self.writeSerialisation.unlock() }

        let sampleURL = libraryStore.drawerRootURL(for: sample, rootURL: rootURL)
        let sampleJSONURL = sampleURL.appending(path: "sample.json")
        try LibraryWriteLease.shared.ensureWritable(sampleJSONURL)

        var disk: LibrarySample
        do {
            let data = try Data(contentsOf: sampleJSONURL)
            disk = try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: data)
        } catch {
            throw LibraryNoteError.sampleUnreadable(error.localizedDescription)
        }
        guard disk.id == sample.id else {
            throw LibraryNoteError.sampleUnreadable("sample id mismatch")
        }

        if let phoneOp,
           let recorded = disk.appliedPhoneOps?.first(where: { $0.operationId == phoneOp.operationId }) {
            guard recorded.operationHash == phoneOp.operationHash else {
                throw LibraryNoteError.phoneOperationHashMismatch
            }
            // Idempotent replay: return existing disk sample without overwriting newer manual edits.
            return disk
        }

        guard disk.deletedAt == nil else {
            throw LibraryNoteError.sampleInTrash
        }

        let currentText = Self.resolvedNotes(for: disk)
        let currentHash = Self.notesHash(for: currentText)
        if let expectedNotesHash, currentHash != expectedNotesHash {
            throw LibraryNoteError.staleNotes(currentNotes: currentText, currentHash: currentHash)
        }

        let normalizedNew = Self.normalize(newNotes)
        // Always persist an explicit String (including "") so cleared notes never fall back to legacy metadata["note"].
        disk.notes = normalizedNew
        disk.updatedAt = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        if let phoneOp {
            var ops = disk.appliedPhoneOps ?? []
            ops.append(phoneOp)
            disk.appliedPhoneOps = ops
        }

        try libraryStore.writeJSONChecked(disk, to: sampleJSONURL)
        libraryStore.invalidateNodeCache(at: sampleURL)
        libraryStore.invalidateNodeCache(at: sampleURL.deletingLastPathComponent())
        return disk
    }

    func markPhoneOpCloudAcked(
        sample: LibrarySample,
        operationId: String,
        ackedAt: Date = Date(),
        rootURL: URL
    ) throws {
        Self.writeSerialisation.lock()
        defer { Self.writeSerialisation.unlock() }

        let sampleURL = libraryStore.drawerRootURL(for: sample, rootURL: rootURL)
        let sampleJSONURL = sampleURL.appending(path: "sample.json")
        try LibraryWriteLease.shared.ensureWritable(sampleJSONURL)
        let data = try Data(contentsOf: sampleJSONURL)
        var disk = try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: data)
        guard var ops = disk.appliedPhoneOps,
              let index = ops.firstIndex(where: { $0.operationId == operationId }) else { return }
        if ops[index].cloudAckedAt != nil { return }
        ops[index].cloudAckedAt = ackedAt
        disk.appliedPhoneOps = ops
        try libraryStore.writeJSONChecked(disk, to: sampleJSONURL)
        libraryStore.invalidateNodeCache(at: sampleURL)
        libraryStore.invalidateNodeCache(at: sampleURL.deletingLastPathComponent())
    }
}
