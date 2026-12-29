import Foundation
import SpinLabCore

// MARK: - WP8 — V1 → V2 migration tool: vocabulary (design-11 §6.2–§6.6.2, §7)

enum MigrationSeverity: String, Codable, Equatable, Sendable {
    /// Stops the build until the finding is resolved or its `id` is named as an accepted decision.
    case blocking
    /// Reported; never stops the build.
    case warning
    case info
}

/// One result of the read-only preflight (P1–P14). `id` is stable, so a user decision can name it.
struct PreflightFinding: Codable, Equatable, Hashable, Sendable {
    var id: String
    var check: String
    var severity: MigrationSeverity
    var subject: String
    var detail: String
    var items: [String] = []
}

/// `_spinlab/migration_in_progress.json`: the copy is not a finished Library while this file exists.
struct MigrationSentinel: Codable, Equatable, Sendable {
    var migrationID: String
    var sourceLibraryId: String?
    var reportDirectory: String
    var startedAtUTC: String
}

/// `_spinlab/migrated_to.json`: this Library is an archive (or a rolled-back copy) and opens read-only.
struct MigrationTombstone: Codable, Equatable, Sendable {
    enum Direction: String, Codable, Sendable { case migrated, rolledBack }
    var direction: Direction
    var migratedTo: String
    var migrationID: String
    var writtenAtUTC: String
    var reportDirectory: String?
}

enum MigrationMarkers {
    static let sentinelPath = "_spinlab/migration_in_progress.json"
    static let tombstonePath = "_spinlab/migrated_to.json"

    static func sentinelURL(_ root: URL) -> URL { root.appending(path: sentinelPath) }
    static func tombstoneURL(_ root: URL) -> URL { root.appending(path: tombstonePath) }

    static func read<T: Decodable>(_ type: T.Type, at url: URL, fileManager: FileManager = .default) throws -> T? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            throw MigrationError.markerUnreadable(url.lastPathComponent, error.localizedDescription)
        }
    }

    static func write<T: Encodable>(_ value: T, to url: URL, fileManager: FileManager = .default) throws {
        try LibraryWriteLease.shared.ensureWritable(url)
        let encoder = LibraryJSON.encoder(.manifest)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AtomicFileWriter.writeInExistingDirectory(encoder.encode(value), to: url)
    }

    static func utcNow() -> String { ISO8601DateFormatter().string(from: Date()) }
}

enum MigrationError: LocalizedError, Equatable {
    case sourceNotV1(String)
    case sourceAlreadyMigrated(String)
    case sourceInUse
    case copyInUse
    case targetNotEmpty(String)
    case targetBelongsToOtherMigration(String)
    case targetInsideSource
    case reportMissing(String)
    case reportDirectoryInsideLibrary
    case markerUnreadable(String, String)
    case dispositionList(String)
    case preflightBlocked([String])
    case sourceChanged([String])
    case reconcileFailed([String])
    case ingestFailed(String)
    case wrongPhase(String)
    case rollbackRefused(String)
    case bookmarkFailed(String)
    case settingsOverlap(String)

    var errorDescription: String? {
        switch self {
        case let .sourceNotV1(reason): return "The source is not a V1 Library: \(reason)"
        case let .sourceAlreadyMigrated(target): return "The source Library was already migrated (to \(target)). Nothing was changed."
        case .sourceInUse: return "Another SpinLab holds this Library open. Close it and try again; nothing was changed."
        case .copyInUse: return "The migrated copy is open in a SpinLab. Close that SpinLab and try again; nothing was changed."
        case let .targetNotEmpty(path): return "The target folder '\(path)' is not empty and is not an unfinished copy of this migration. Nothing was written. If it is a finished copy whose tombstone is missing, run --write-migration-tombstone instead."
        case let .targetBelongsToOtherMigration(id): return "The target holds an unfinished copy from another migration (\(id)). Nothing was written."
        case let .reportMissing(path): return "This unfinished copy was started with the report folder '\(path)', which cannot be found. Point the tool at that report folder to continue; nothing was changed."
        case .targetInsideSource: return "The target and the source Library must be separate folders."
        case .reportDirectoryInsideLibrary: return "The report folder must be outside both Libraries."
        case let .markerUnreadable(name, reason): return "'\(name)' cannot be read: \(reason). Stopped (fail-closed)."
        case let .dispositionList(reason): return "The 3ω disposition list was refused: \(reason). Nothing was migrated."
        case let .preflightBlocked(ids): return "The preflight found \(ids.count) unresolved conflict(s); nothing was built. Decide each (--accept <id>) or fix the source: \(ids.prefix(10).joined(separator: ", "))"
        case let .sourceChanged(paths): return "The source Library changed during the migration (\(paths.prefix(3).joined(separator: ", "))); stopped."
        case let .reconcileFailed(differences): return "The copy does not match the source: \(differences.prefix(3).joined(separator: "; "))."
        case let .ingestFailed(reason): return "A Source could not be stored: \(reason)"
        case let .wrongPhase(reason): return "That step is not possible now: \(reason)"
        case let .rollbackRefused(reason): return "Rollback refused: \(reason)"
        case let .bookmarkFailed(reason): return "The new Library location could not be remembered by macOS (\(reason)); the setting was not changed."
        case let .settingsOverlap(reason): return "The new Library location conflicts with a setting: \(reason)"
        }
    }
}

/// Test-only crash points; a thrown error behaves like a crash and nothing is cleaned up.
enum MigrationFaultPoint: Equatable, Sendable {
    case afterSentinel
    case duringWipe
    case afterDirectories
    case afterMarker
    case beforeSource(Int)
    case afterSource(Int)
    case beforeReconcile
    case afterReconcile
    case beforeSentinelRemoval
    case afterSentinelRemoval
    case beforeSettingsSwitch
    case afterSettingsSwitch
    case beforeTombstone
    case afterTombstone
    case rollbackBeforeTargetTombstone
    case rollbackAfterTargetTombstone
    case rollbackAfterSourceTombstoneRemoved
}
