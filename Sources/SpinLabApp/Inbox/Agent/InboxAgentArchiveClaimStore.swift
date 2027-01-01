// Tracks archive files whose Library step has not finished so archive scanning waits for the original confirmation or answers.
import Foundation
import SpinLabCore

struct InboxAgentArchiveClaimStore {
    struct Claim: Codable, Equatable {
        var companions: [String]
    }

    struct Record: Codable, Equatable {
        var schema = "spinlab.archive-intake-claims/v1"
        /// Canonical library root -> canonical archive analysis-input path -> claim details.
        var libraries: [String: [String: Claim]] = [:]
    }

    var url: URL = AppInternalPaths().appSupportDirectoryURL.appending(path: "archive_intake_claims.json")

    /// Throws when the file exists but cannot be read so a lost claim never allows unconfirmed auto-import.
    func load() throws -> Record {
        guard FileManager.default.fileExists(atPath: url.path) else { return Record() }
        return try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
    }

    func save(_ record: Record) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(record).write(to: url, options: .atomic)
    }

    /// Loads, edits, and saves under a cross-process advisory lock so the app and CLI never overwrite each other.
    @discardableResult
    func mutate<T>(_ edit: (inout Record) throws -> T) throws -> T {
        let lockURL = url.appendingPathExtension("lock")
        try FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            throw AppError.io("cannot open archive claim lock file at \(lockURL.path)")
        }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else {
            throw AppError.io("cannot lock archive claim record at \(lockURL.path)")
        }
        defer { _ = flock(fd, LOCK_UN) }
        var record = try load()
        let before = record
        let result = try edit(&record)
        if record != before { try save(record) }
        return result
    }

    func claim(libraryRoot: URL, analysisInput: URL, companions: [URL]) throws {
        let libKey = InboxAgentArchivePlanner.canonical(libraryRoot).path
        let inputKey = InboxAgentArchivePlanner.canonical(analysisInput).path
        let companionPaths = companions.map { InboxAgentArchivePlanner.canonical($0).path }.sorted()
        try mutate { record in
            var claims = record.libraries[libKey] ?? [:]
            claims[inputKey] = Claim(companions: companionPaths)
            record.libraries[libKey] = claims
        }
    }

    func release(libraryRoot: URL, analysisInput: URL) throws {
        let libKey = InboxAgentArchivePlanner.canonical(libraryRoot).path
        let inputKey = InboxAgentArchivePlanner.canonical(analysisInput).path
        try mutate { record in
            guard var claims = record.libraries[libKey] else { return }
            claims.removeValue(forKey: inputKey)
            if claims.isEmpty {
                record.libraries.removeValue(forKey: libKey)
            } else {
                record.libraries[libKey] = claims
            }
        }
    }

    func claimedPaths(libraryRoot: URL) throws -> Set<String> {
        let libKey = InboxAgentArchivePlanner.canonical(libraryRoot).path
        guard let claims = try load().libraries[libKey] else { return [] }
        var paths = Set<String>()
        for (inputPath, claim) in claims {
            paths.insert(inputPath)
            paths.formUnion(claim.companions)
        }
        return paths
    }
}
