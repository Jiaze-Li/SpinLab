import Foundation

// MARK: - WP0 — consistent Storage v2 backup: vocabulary
//
// A backup is one complete snapshot directory (`spinlab-backup-<UTC>/`), never an incremental
// mirror. Its `backup_manifest.json` is written last and lists every file with size and SHA-256,
// so a snapshot can be checked on its own at any later time (design-11 §6.6.1).

struct V2BackupFileEntry: Codable, Equatable, Sendable {
    var path: String
    var size: Int
    var sha256: String
}

struct V2BackupAssetCounts: Codable, Equatable, Sendable {
    var assets: Int
    var datasets: Int
    var plots: Int
    /// Operations that were `pending` in the snapshot (the state of a crash scene); recovered on open.
    var pendingOperations: Int
}

/// A thing the Library depends on that lives outside its folder (Registry workbook, Rules Book,
/// settings, import queue). Recorded, not copied.
struct V2BackupExternalItem: Codable, Equatable, Sendable {
    var name: String
    var path: String
    var exists: Bool
}

struct V2BackupManifest: Codable, Equatable, Sendable {
    static let currentFormatVersion = 1
    static let fileName = "backup_manifest.json"

    var formatVersion: Int
    var createdAtUTC: String
    var appVersion: String
    var layoutVersion: Int
    var libraryId: String?
    var directories: [String]
    var files: [V2BackupFileEntry]
    var assetCounts: V2BackupAssetCounts
    var externalItems: [V2BackupExternalItem]
}

enum V2BackupError: LocalizedError, Equatable {
    case notV2Library(String)
    case notWritableInstance
    case insufficientSpace(needed: Int64, available: Int64)
    case unstableLibrary
    case incomplete(String)
    case verificationFailed([String])
    case unknownFormat(Int)
    case restoreTargetNotEmpty(String)
    case noSuchBackup(String)

    var errorDescription: String? {
        switch self {
        case let .notV2Library(reason):
            return "A consistent backup needs a healthy Storage v2 Library: \(reason)"
        case .notWritableInstance:
            return "This SpinLab does not hold the write lease of this Library, so it will not back it up."
        case let .insufficientSpace(needed, available):
            return "Not enough free space for a backup (needs about \(needed) bytes, \(available) available). Nothing was written."
        case .unstableLibrary:
            return "The Library kept changing while it was being copied. No backup was made; try again when nothing is writing."
        case let .incomplete(reason):
            return "The backup could not be completed: \(reason). The previous backups are unchanged."
        case let .verificationFailed(problems):
            return "The backup failed verification: \(problems.prefix(3).joined(separator: "; "))"
        case let .unknownFormat(version):
            return "This backup has an unknown format version (\(version)); it will not be restored."
        case let .restoreTargetNotEmpty(path):
            return "Restore only goes into an empty folder, and '\(path)' is not empty. Nothing was written."
        case let .noSuchBackup(path):
            return "'\(path)' is not a complete backup."
        }
    }
}

/// Test-only crash points of a backup run (same style as `AssetFaultPoint`).
enum V2BackupFaultPoint: Equatable, Sendable {
    case afterDatabaseSnapshot
    case duringFileCopy
    case afterFileCopy
    case beforeManifest
    case afterManifest
    case beforePromote
    case afterPromote
}

extension V2BackupExternalItem {
    /// The places outside the Library folder that the Library still depends on (design-11 P12).
    static func items(from settings: LibrarySettings, fileManager: FileManager = .default) -> [V2BackupExternalItem] {
        let candidates: [(String, String?)] = [
            ("Registry (internal copy)", settings.registryInternalPath),
            ("Registry (source)", settings.registrySourcePath),
            ("Obsidian vault", settings.obsidianExperimentVaultPath),
            ("Web Library repository", settings.webLibraryRepoPath)
        ]
        return candidates.compactMap { name, path in
            guard let path, !path.isEmpty else { return nil }
            return V2BackupExternalItem(name: name, path: path, exists: fileManager.fileExists(atPath: path))
        }
    }
}
