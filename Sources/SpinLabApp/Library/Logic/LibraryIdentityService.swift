import Foundation
import SpinLabCore

struct LibraryIdentityRecord: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var libraryId: String
    var createdAt: String
}

enum LibraryIdentityError: LocalizedError, Equatable {
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case let .unreadable(reason):
            return "Could not read '_spinlab/library_identity.json': \(reason)"
        }
    }
}

/// Manages the stable Library UUID stored at `_spinlab/library_identity.json`.
enum LibraryIdentityService {
    static let relativePath = "_spinlab/library_identity.json"

    static func fileURL(rootURL: URL) -> URL {
        rootURL.appending(path: relativePath)
    }

    static func readLibraryId(rootURL: URL) throws -> String? {
        let url = fileURL(rootURL: rootURL)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            let record = try JSONDecoder().decode(LibraryIdentityRecord.self, from: data)
            let trimmed = record.libraryId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard record.schemaVersion == 1, !trimmed.isEmpty else {
                throw LibraryIdentityError.unreadable("invalid schemaVersion or empty libraryId")
            }
            return trimmed
        } catch let error as LibraryIdentityError {
            throw error
        } catch {
            throw LibraryIdentityError.unreadable(error.localizedDescription)
        }
    }

    @discardableResult
    static func ensureLibraryId(rootURL: URL, libraryStore: LibraryStore) throws -> String {
        if let existing = try readLibraryId(rootURL: rootURL) {
            return existing
        }
        let url = fileURL(rootURL: rootURL)
        try LibraryWriteLease.shared.ensureWritable(url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let record = LibraryIdentityRecord(
            schemaVersion: 1,
            libraryId: id,
            createdAt: ISO8601DateFormatter().string(from: Date())
        )
        try libraryStore.writeJSONChecked(record, to: url)
        return id
    }
}
