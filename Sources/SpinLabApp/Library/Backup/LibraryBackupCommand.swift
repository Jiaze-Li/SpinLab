import Foundation
import SpinLabCore

/// Strict, headless comparison and restore of Library backups, including historical versions.
enum LibraryBackupCommand {
    static let modes = Array(options.keys)
    private static let options: [String: Set<String>] = [
        "--compare-v2-backups": ["--before", "--after"],
        "--restore-v2-backup": ["--backup", "--target", "--file"],
    ]

    /// The process exit code; the mode is the first word.
    static func launch(arguments: [String]) -> Int32 {
        do {
            let output = try execute(mode: arguments[1], arguments: Array(arguments.dropFirst()))
            print(output)
            return 0
        } catch {
            // failure-handled: reported on stderr with a non-zero exit code
            fputs("SpinLab backup error: \(error.localizedDescription)\n", stderr)
            return 2
        }
    }

    struct Environment {
        var settingsStore = LibrarySettingsStore()
        var isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active
    }

    static func execute(mode: String, arguments: [String], environment: Environment = Environment()) throws -> String {
        guard arguments.first == mode, let known = options[mode] else { throw AppError.validation("Unknown backup command") }
        let words = try StrictArguments.parse(
            arguments, after: 0, values: known,
            usage: ([mode] + known.sorted().map { "\($0) <…>" }).joined(separator: " ")
        )
        func value(_ flag: String) -> String? { words[flag] }
        func url(_ flag: String) throws -> URL {
            guard let path = value(flag) else { throw AppError.validation("\(mode) needs \(flag) <folder>") }
            return try insideIsolation(URL(fileURLWithPath: path, isDirectory: true), flag)
        }
        func insideIsolation(_ url: URL, _ flag: String) throws -> URL {
            if let isolation = environment.isolation, !isolation.authorizes(url) {
                throw AppError.validation("Isolated test mode: \(flag) must be inside the isolated folders")
            }
            return url
        }
        switch mode {
        case "--compare-v2-backups":
            let diff = try BackupDifference(before: url("--before"), after: url("--after"), service: LibraryV2BackupService())
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return String(decoding: try encoder.encode(diff), as: UTF8.self)
        default:
            let service = LibraryV2BackupService()
            let target = try url("--target")
            let backup = try url("--backup")
            let destination = LibraryWriteLease.canonicalPath(of: target)
            let settings = environment.settingsStore.load()
            let version = backup.lastPathComponent.hasPrefix(FrozenSnapshot.prefix) ? backup.deletingLastPathComponent() : backup
            for path in [settings.rootPath, settings.backupPath, version.path].compactMap({ $0 }) where !path.isEmpty {
                let root = LibraryWriteLease.canonicalPath(of: URL(fileURLWithPath: path))
                guard destination != root, !destination.hasPrefix(root + "/") else {
                    throw AppError.validation("Restore outside the Library and backup folders")
                }
            }
            if let path = value("--file") {
                try service.exportFile(path, from: backup, to: URL(fileURLWithPath: target.path, isDirectory: false))
                return "Exported."
            }
            try service.restore(backupURL: backup, to: target)
            return "Restored."
        }
    }
}
