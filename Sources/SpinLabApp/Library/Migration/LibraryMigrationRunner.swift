import Foundation
import SpinLabCore

/// WP8 — headless entry of the migration tool, the same binary as the app (design-11 §6.6.2-1).
/// No window, background task or app state exists in this mode. Modes:
/// `--migrate-v1-library`, `--write-migration-tombstone`, `--rollback-migration`, `--restore-v2-backup`.
enum LibraryMigrationRunner {
    private static let modes = ["--migrate-v1-library", "--write-migration-tombstone", "--rollback-migration", "--restore-v2-backup", "--switch-library-root"]

    /// nil when the launch is not a migration mode, otherwise the process exit code.
    static func runIfRequested(arguments: [String]) -> Int32? {
        guard let mode = modes.first(where: arguments.contains) else { return nil }
        do {
            let output = try execute(mode: mode, arguments: arguments)
            print(output)
            return 0
        } catch {
            // failure-handled: reported on stderr with a non-zero exit code
            fputs("SpinLab migration error: \(error.localizedDescription)\n", stderr)
            return 2
        }
    }

    static func execute(mode: String, arguments: [String]) throws -> String {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        func url(_ flag: String) throws -> URL {
            guard let path = value(flag) else { throw AppError.validation("\(mode) needs \(flag) <folder>") }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        switch mode {
        case "--migrate-v1-library":
            let policy: DispositionListPolicy
            if arguments.contains("--no-3omega-list") {
                policy = .notApplicable
            } else if let list = value("--disposition-list"), let digest = value("--disposition-digest") {
                policy = .required(url: URL(fileURLWithPath: list), expectedDigest: digest)
            } else {
                throw AppError.validation("Give --disposition-list <file> --disposition-digest <sha256>, or --no-3omega-list for a Library without 3ω data.")
            }
            var accepted = Set<String>()
            var index = 0
            while index < arguments.count {
                if arguments[index] == "--accept", arguments.indices.contains(index + 1) { accepted.insert(arguments[index + 1]) }
                index += 1
            }
            let session = MigrationSession(options: .init(
                sourceRoot: try url("--source"), targetRoot: try url("--target"), reportDirectory: try url("--report-dir"),
                acceptedFindingIDs: accepted, dispositionPolicy: policy
            ))
            defer { session.abandon() }
            try session.freeze()
            let outcome = try session.preflight()
            if !outcome.unresolved.isEmpty {
                return "Preflight stopped: \(outcome.unresolved.count) unresolved conflict(s). Re-run with --accept <id> per decision.\n"
                    + outcome.unresolved.map { "  \($0.id): \($0.detail)" }.joined(separator: "\n")
            }
            let result = try session.build()
            return "Preflight: \(outcome.findings.count) finding(s). Built \(result.samples.count) sample(s), \(result.sources.count) source(s). The source is frozen; run --write-migration-tombstone after switching."
        case "--write-migration-tombstone":
            let session = MigrationSession(options: .init(
                sourceRoot: try url("--source"), targetRoot: try url("--target"), reportDirectory: try url("--report-dir"), dispositionPolicy: .notApplicable
            ))
            defer { session.abandon() }
            try session.freeze()
            try session.completeInterruptedHandover()
            return "Tombstone written."
        case "--switch-library-root":
            try LibraryRootSwitch.apply(newRoot: try url("--target"), reportDirectory: try url("--report-dir"))
            return "Library root switched; the previous settings are kept in the report folder."
        case "--rollback-migration":
            let outcome = try MigrationRollback.run(sourceRoot: try url("--source"), targetRoot: try url("--target"))
            if outcome.alreadyRolledBack { return "Already rolled back." }
            if let report = value("--report-dir") { try LibraryRootSwitch.restore(reportDirectory: URL(fileURLWithPath: report, isDirectory: true)) }
            return "Rolled back. \(outcome.writesAfterSwitch.count) write(s) in the copy since the switch are listed in the report folder."
        default:
            let restored = try LibraryV2BackupService().restore(backupURL: try url("--backup"), to: try url("--target"))
            return "Restored backup of \(restored.layoutVersion)."
        }
    }
}
