import Foundation
import SpinLabCore

/// WP8 — headless entry of the migration tool, the same binary as the app (design-11 §6.6.2-1).
/// No window, background task or app state exists in this mode. Modes:
/// `--migrate-v1-library`, `--write-migration-tombstone`, `--rollback-migration`, `--restore-v2-backup`.
enum MigrationRunnerError: LocalizedError {
    case stopped([String])

    var errorDescription: String? {
        switch self {
        case let .stopped(lines): return "Preflight stopped: \(lines.count) unresolved conflict(s). Re-run with --accept <id> per decision.\n" + lines.joined(separator: "\n")
        }
    }
}

enum LibraryMigrationRunner {
    static let modes = Array(options.keys)

    /// The options each mode takes a value for.
    private static let options: [String: Set<String>] = [
        "--migrate-v1-library": ["--source", "--target", "--report-dir", "--disposition-list", "--disposition-digest"],
        "--write-migration-tombstone": ["--source", "--target", "--report-dir"],
        "--rollback-migration": ["--source", "--target", "--report-dir"],
        "--compare-v2-backups": ["--before", "--after"],
        "--restore-v2-backup": ["--backup", "--target", "--file"],
        "--switch-library-root": ["--target", "--report-dir"],
    ]

    /// The process exit code; the mode is the first word.
    static func launch(arguments: [String]) -> Int32 {
        do {
            let output = try execute(mode: arguments[1], arguments: Array(arguments.dropFirst()))
            print(output)
            return 0
        } catch {
            // failure-handled: reported on stderr with a non-zero exit code
            fputs("SpinLab migration error: \(error.localizedDescription)\n", stderr)
            return 2
        }
    }

    /// What the tool needs from its surroundings, injectable so tests never touch the real Rules Book,
    /// the real settings file or a real terminal.
    struct Environment {
        /// Shows a line at once (the run then waits for the user).
        var announce: (String) -> Void = { print($0); fflush(stdout) }
        /// True when the user confirms that the app now uses the copy. Reads one line from the terminal.
        var confirmHandover: () -> Bool = { readLine(strippingNewline: true)?.lowercased() == "tombstone" }
        /// Makes the rule loader read the Rules Book the app uses (read only: nothing in it is created or changed).
        var configureRules: () -> String = LibraryMigrationRunner.configureRulesLikeTheApp
        var settingsStore: LibrarySettingsStore = LibrarySettingsStore()
        /// Where the lock files go; nil is the per-user folder every SpinLab shares.
        var leaseDirectory: URL?
        /// Set in an isolated test launch: every folder the tool is given must be inside the isolated folders.
        var isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active
        /// P12: the places outside the Library that must stay valid after the switch (only looked at, never written).
        var externalItems: (LibrarySettingsStore) -> [MigrationPreflight.ExternalItem] = LibraryMigrationRunner.externalItemsLikeTheApp
        /// How the build standardizes; nil uses the app's own configuration (the Rules Book configured above).
        /// Tests pass one bound to their own Rules Book, so another suite reconfiguring the global loader cannot change it (#440).
        var mappingConfiguration: MeasurementMappingConfiguration?

        func lease(_ name: String) -> LibraryWriteLease {
            LibraryWriteLease(lockDirectory: leaseDirectory?.appending(path: name, directoryHint: .isDirectory))
        }
    }

    /// The migration standardizes through the same Rules Book as the app (design: same mapping configuration),
    /// not through defaults. Runs before the build because this mode starts before the app configures the loader.
    static func configureRulesLikeTheApp() -> String {
        MainActor.assumeIsolated {
            let settings = RulesBookSettings()
            guard let paths = settings.rulesBookPaths else {
                if let problem = settings.loadProblem { return "\(problem). Table files stay Source-only." }
                return "No Rules Book is configured on this Mac: table files stay Source-only."
            }
            RuleLoader.configure(bookPaths: paths, internalPaths: settings.internalPaths)
            _ = RuleLoader.shared.reloadCached()
            return "Rules Book in use: \(paths.configDirectoryURL.path)"
        }
    }

    /// The outside places of design-11 §3.1 P12, read from the settings the app uses:
    /// Web Library, backup folder, Rules Book, the pending import queue and the settings file itself.
    /// A place that is not configured is still listed (empty path), so the preflight reports it as missing.
    static func externalItemsLikeTheApp(settingsStore: LibrarySettingsStore) -> [MigrationPreflight.ExternalItem] {
        let settings = settingsStore.load()
        var items: [MigrationPreflight.ExternalItem] = []
        if let web = settings.webLibraryRepoPath, !web.isEmpty { items.append(.init(name: "Web Library repository", path: web)) }
        items.append(.init(name: "Backup folder", path: settings.backupPath ?? ""))
        let rulesBook = MainActor.assumeIsolated { RulesBookSettings().rulesBookURL?.path }
        items.append(.init(name: "Rules Book", path: rulesBook ?? ""))
        let dataDirectory = settingsStore.settingsURL.deletingLastPathComponent()
        items.append(.init(name: "Pending import queue", path: dataDirectory.appending(path: "pending_imports.json").path))
        items.append(.init(name: "Library settings", path: settingsStore.settingsURL.path))
        return items
    }

    /// `arguments` start with the mode; every word is checked before anything is read or written.
    static func execute(mode: String, arguments: [String], environment: Environment = Environment()) throws -> String {
        let known = options[mode] ?? []
        let migrates = mode == "--migrate-v1-library"
        let words = try StrictArguments.parse(
            arguments, after: 0, values: known, flags: migrates ? ["--no-3omega-list"] : [], repeatable: migrates ? ["--accept"] : [],
            usage: ([mode] + known.sorted().map { "\($0) <…>" } + (migrates ? ["--no-3omega-list", "--accept <id>"] : [])).joined(separator: " ")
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
        case "--migrate-v1-library":
            let policy: DispositionListPolicy
            if words.has("--no-3omega-list") {
                policy = .notApplicable
            } else if let list = value("--disposition-list"), let digest = value("--disposition-digest") {
                policy = .required(url: try insideIsolation(URL(fileURLWithPath: list), "--disposition-list"), expectedDigest: digest)
            } else {
                throw AppError.validation("Give --disposition-list <file> --disposition-digest <sha256>, or --no-3omega-list for a Library without 3ω data.")
            }
            let session = MigrationSession(
                options: .init(
                    sourceRoot: try url("--source"), targetRoot: try url("--target"), reportDirectory: try url("--report-dir"),
                    acceptedFindingIDs: Set(words.all("--accept")), dispositionPolicy: policy, externalItems: environment.externalItems(environment.settingsStore),
                    mappingConfiguration: environment.mappingConfiguration
                ),
                frozenLease: environment.lease("source"), targetLease: environment.leaseDirectory == nil ? .shared : environment.lease("copy")
            )
            defer { session.abandon() }
            try session.freeze()
            environment.announce(environment.configureRules())
            let outcome = try session.preflight()
            if !outcome.unresolved.isEmpty {
                // A stopped migration is a failure for any script that drives the tool: the lines go to the error message.
                throw MigrationRunnerError.stopped(outcome.unresolved.map { "  \($0.id): \($0.detail)" })
            }
            let result = try session.build()
            // The source lock is held from here until the tombstone: the same run waits for the user.
            environment.announce(
                "Preflight: \(outcome.findings.count) finding(s). Built \(result.samples.count) sample(s), \(result.sources.count) source(s). "
                    + "The source stays frozen. Switch SpinLab to the copy now (--switch-library-root --target \(try url("--target").path) --report-dir <report folder>), "
                    + "then type 'tombstone' and press Enter here to mark the source as migrated. Anything else leaves the source without a tombstone."
            )
            guard environment.confirmHandover() else {
                return "No tombstone written; the copy is complete and the source is unchanged. After switching, run --write-migration-tombstone."
            }
            try session.completeHandover()
            return "Tombstone written; the source Library is now a read-only archive."

        case "--write-migration-tombstone":
            let session = MigrationSession(
                options: .init(
                    sourceRoot: try url("--source"), targetRoot: try url("--target"), reportDirectory: try url("--report-dir"), dispositionPolicy: .notApplicable
                ),
                frozenLease: environment.lease("source"), targetLease: environment.leaseDirectory == nil ? .shared : environment.lease("copy")
            )
            defer { session.abandon() }
            try session.freeze()
            try session.completeInterruptedHandover()
            return "Tombstone written."
        case "--switch-library-root":
            // An isolated launch only accepts its own Library Root as the stored root; any other root would make
            // every later isolated launch with this configuration refuse to start.
            if let isolation = environment.isolation, !isolation.authorizesLibraryRoot(try url("--target")) {
                throw AppError.validation("Isolated test mode: --switch-library-root --target must be the isolated Library Root")
            }
            try LibraryRootSwitch.apply(newRoot: try url("--target"), reportDirectory: try url("--report-dir"), store: environment.settingsStore)
            return "Library root switched; the previous settings are kept in the report folder."
        case "--rollback-migration":
            let givenReportDirectory = try value("--report-dir").map { try insideIsolation(URL(fileURLWithPath: $0, isDirectory: true), "--report-dir") }
            let outcome = try MigrationRollback.run(
                sourceRoot: try url("--source"), targetRoot: try url("--target"), frozenLease: environment.lease("source"), targetLease: environment.lease("copy")
            )
            // The settings go back on every run, also on a rerun: the first run may have stopped before this step.
            let reportDirectory = givenReportDirectory ?? outcome.reportDirectory
            let restored = try reportDirectory.map { try LibraryRootSwitch.restore(reportDirectory: $0, store: environment.settingsStore) } ?? false
            let settingsNote = restored ? "The previous settings are restored." : "No saved settings were found: choose the Library folder again in SpinLab."
            if outcome.alreadyRolledBack { return "Already rolled back. \(settingsNote)" }
            return "Rolled back. \(outcome.writesAfterSwitch.count) write(s) in the copy since the switch are listed in the report folder. \(settingsNote)"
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
