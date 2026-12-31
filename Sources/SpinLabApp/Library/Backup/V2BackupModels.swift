import Foundation

// MARK: - Storage v2 backup: vocabulary
//
// A backup is one complete snapshot directory (`spinlab-catalogue-<UTC>/`) with what only the Library has. Its
// `backup_manifest.json` is written last and lists every file with size and SHA-256, so a snapshot can be
// checked on its own at any later time, and also every file it leaves out (`V2BackupMeasurementData`).

struct V2BackupFileEntry: Codable, Equatable, Sendable {
    var path: String
    var size: Int
    var sha256: String
    /// Only for an original file that was left out: where the personal archive had the same content.
    var archivePath: String? = nil
}

struct V2BackupManifest: Codable, Equatable, Sendable {
    /// Version 1 was the backup of the whole Library, which left nothing out. It can still be restored.
    static let currentFormatVersion = 2
    static let fileName = "backup_manifest.json"

    var formatVersion: Int
    var createdAtUTC: String
    var appVersion: String
    var layoutVersion: Int
    var libraryId: String?
    var directories: [String]
    var files: [V2BackupFileEntry]
    var leftOut: [V2BackupFileEntry]? = nil

    /// Original files that no archive folder has, so the backup holds them itself.
    var unarchivedOriginals: Int { files.filter { $0.path.hasSuffix("/payload.bin") }.count }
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
            return "The backup could not be completed: \(reason.hasSuffix(".") ? String(reason.dropLast()) : reason). The previous backups are unchanged."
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
