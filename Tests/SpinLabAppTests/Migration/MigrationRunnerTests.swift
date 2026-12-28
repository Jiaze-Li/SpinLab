import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// The command-line tool end to end, with every outside dependency (locks, settings file, terminal,
/// Rules Book) replaced by a temporary one.
@Suite("WP8 command-line tool", .rulesGlobalState)
struct MigrationRunnerTests {
    typealias M = MigrationTestSupport

    private func environment(_ f: M.Fixture, store: LibrarySettingsStore? = nil, confirm: @escaping () -> Bool = { false }, rules: @escaping () -> String = { "" }) -> LibraryMigrationRunner.Environment {
        var env = LibraryMigrationRunner.Environment()
        env.announce = { _ in }
        env.confirmHandover = confirm
        env.configureRules = rules
        env.leaseDirectory = f.base.appending(path: "cli-leases")
        env.externalItems = { _ in [] }
        if let store { env.settingsStore = store }
        return env
    }

    private func migrateArguments(_ f: M.Fixture) -> [String] {
        ["--migrate-v1-library", "--source", f.source.path, "--target", f.target.path, "--report-dir", f.report.path, "--no-3omega-list"]
    }

    @Test("a migration stopped by the preflight is an error, so a script sees a non-zero exit")
    func stoppedPreflightFails() throws {
        let f = try M.makeFixture { f in
            let url = f.source.appending(path: "batches/PN/PN501/samples/PN501-A/sample.json")
            var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            object.removeValue(forKey: "sampleUID")
            try M.write(object, to: url)
        }
        defer { f.cleanup() }
        #expect(throws: MigrationRunnerError.self) {
            _ = try LibraryMigrationRunner.execute(mode: "--migrate-v1-library", arguments: migrateArguments(f), environment: environment(f))
        }
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
    }

    @Test("the run holds the source lock while it waits, then writes the tombstone after the confirmation")
    func holdsLockUntilConfirmed() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        var lockHeldWhileWaiting = false
        var tombstoneWhileWaiting = true
        let output = try LibraryMigrationRunner.execute(
            mode: "--migrate-v1-library", arguments: migrateArguments(f),
            environment: environment(f, confirm: {
                let other = LibraryWriteLease(lockDirectory: f.base.appending(path: "cli-leases/source"))
                if case .readOnly = other.acquire(rootURL: f.source) { lockHeldWhileWaiting = true }
                other.release()
                tombstoneWhileWaiting = FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path)
                return true
            })
        )
        #expect(lockHeldWhileWaiting)
        #expect(!tombstoneWhileWaiting)
        #expect(output.contains("Tombstone written"))
        #expect(FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path))
    }

    @Test("without the confirmation no tombstone is written and the lock is given back; the recovery mode finishes it")
    func unconfirmedThenRecovered() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let output = try LibraryMigrationRunner.execute(mode: "--migrate-v1-library", arguments: migrateArguments(f), environment: environment(f))
        #expect(output.contains("No tombstone written"))
        #expect(!FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path))
        let again = LibraryWriteLease(lockDirectory: f.base.appending(path: "cli-leases/source"))
        #expect(again.acquire(rootURL: f.source) == .writable)
        again.release()
        _ = try LibraryMigrationRunner.execute(
            mode: "--write-migration-tombstone",
            arguments: ["--write-migration-tombstone", "--source", f.source.path, "--target", f.target.path, "--report-dir", f.report.path],
            environment: environment(f)
        )
        #expect(FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path))
    }

    @Test("rolling back again puts the settings back too, even when the first run stopped before that step")
    func rollbackRerunRestoresSettings() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let store = LibrarySettingsStore(settingsURL: f.base.appending(path: "settings/library_settings.json"), isolation: nil)
        var original = LibrarySettings.default
        original.rootPath = f.source.path
        original.allowedBatchPrefixes = ["PN"]
        try store.save(original)
        _ = try LibraryMigrationRunner.execute(
            mode: "--migrate-v1-library", arguments: migrateArguments(f), environment: environment(f, store: store, confirm: { true })
        )
        _ = try LibraryMigrationRunner.execute(
            mode: "--switch-library-root", arguments: ["--switch-library-root", "--target", f.target.path, "--report-dir", f.report.path],
            environment: environment(f, store: store)
        )
        #expect(store.load().rootPath == f.target.path)

        // No --report-dir given: the folder is found through the tombstone.
        let rollback = ["--rollback-migration", "--source", f.source.path, "--target", f.target.path]
        let first = try LibraryMigrationRunner.execute(mode: "--rollback-migration", arguments: rollback, environment: environment(f, store: store))
        #expect(first.contains("Rolled back"))
        #expect(store.load().rootPath == f.source.path)

        // The app is pointed at the copy again (as after a first run that died before restoring); a rerun repairs it.
        var stale = store.load()
        stale.rootPath = f.target.path
        try store.save(stale)
        let second = try LibraryMigrationRunner.execute(mode: "--rollback-migration", arguments: rollback, environment: environment(f, store: store))
        #expect(second.contains("Already rolled back"))
        #expect(store.load().rootPath == f.source.path)
        #expect(store.load().allowedBatchPrefixes == ["PN"])
    }

    @Test("the migration standardizes with the given Rules Book's mapping, not with defaults")
    func usesConfiguredMapping() throws {
        func standardizedCount(withMapping: Bool) throws -> Int {
            try withTempRulesBook { paths, _ in
                if withMapping {
                    let book = "{\"schemaVersion\":1,\"profiles\":[\(P2a.ppmsProfile())]}"
                    try Data(book.utf8).write(to: paths.configDirectoryURL.appending(path: MeasurementMappingBook.fileName))
                }
                let f = try M.makeFixture { f in
                    let a = f.source.appending(path: "batches/PN/PN501/samples/PN501-A")
                    let file = a.appending(path: "measurements/rt/run_RT.dat")
                    try P2a.ppms().write(to: try file.creatingParent())
                    var sidecar = M.sidecar(workflow: "RT", original: "/lab/device1/run_RT.dat", sampleKey: "PN501-A")
                    sidecar.channels = ["ch2"]
                    try M.writeSidecar(sidecar, for: file)
                }
                defer { f.cleanup() }
                // Bound to this Rules Book, not read through the process-global loader that parallel suites reconfigure (#440).
                let bookDirectory = paths.configDirectoryURL
                var env = environment(f)
                env.mappingConfiguration = MeasurementMappingConfiguration(
                    enabledWorkflows: MeasurementMappingConfiguration.production.enabledWorkflows,
                    loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: bookDirectory) },
                    filenameRules: { FilenameRuleSet.empty() }
                )
                _ = try LibraryMigrationRunner.execute(mode: "--migrate-v1-library", arguments: migrateArguments(f), environment: env)
                let reports = try FileManager.default.contentsOfDirectory(at: f.report, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("migration_report-") }
                let decoder = JSONDecoder()
                let report = try decoder.decode(MigrationReport.self, from: Data(contentsOf: try #require(reports.first)))
                return report.sources.filter { $0.oldPath.hasSuffix("run_RT.dat") && !$0.datasetIDs.isEmpty }.count
            }
        }
        #expect(try standardizedCount(withMapping: true) == 1)
        #expect(try standardizedCount(withMapping: false) == 0)
    }

    @Test("in an isolated test launch every folder must be inside the isolated folders; inside them the run completes")
    func isolatedLaunchConfinesFolders() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let outside = FileManager.default.temporaryDirectory.appending(path: "wp9-outside-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        var env = environment(f)
        env.isolation = IsolatedLaunch.Configuration(
            configDirectory: IsolatedLaunch.canonical(outside.appending(path: "config")), libraryRoot: IsolatedLaunch.canonical(f.base)
        )
        let escaped = ["--migrate-v1-library", "--source", f.source.path, "--target", outside.appending(path: "v2").path, "--report-dir", f.report.path, "--no-3omega-list"]
        #expect(throws: AppError.self) { _ = try LibraryMigrationRunner.execute(mode: "--migrate-v1-library", arguments: escaped, environment: env) }
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "v2").path))
        let rollback = ["--rollback-migration", "--source", f.source.path, "--target", f.target.path, "--report-dir", outside.path]
        #expect(throws: AppError.self) { _ = try LibraryMigrationRunner.execute(mode: "--rollback-migration", arguments: rollback, environment: env) }

        let store = LibrarySettingsStore(settingsURL: f.base.appending(path: "settings/library_settings.json"), isolation: nil)
        var switchEnv = env
        switchEnv.settingsStore = store
        let switchToCopy = ["--switch-library-root", "--target", f.target.path, "--report-dir", f.report.path]
        #expect(throws: AppError.self) { _ = try LibraryMigrationRunner.execute(mode: "--switch-library-root", arguments: switchToCopy, environment: switchEnv) }
        #expect(!FileManager.default.fileExists(atPath: store.settingsURL.path))

        let output = try LibraryMigrationRunner.execute(mode: "--migrate-v1-library", arguments: migrateArguments(f), environment: env)
        #expect(output.contains("No tombstone written"))
        #expect(FileManager.default.fileExists(atPath: f.target.appending(path: "_spinlab").path))
    }

    @Test("the command-line run lists the outside places (P12) in its report: present ones as info, missing ones as warnings")
    func reportsExternalPlaces() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        var env = environment(f)
        let present = f.base.appending(path: "backup-folder")
        try Data("x".utf8).write(to: present)
        env.externalItems = { _ in [.init(name: "Backup folder", path: present.path), .init(name: "Rules Book", path: "")] }
        _ = try LibraryMigrationRunner.execute(mode: "--migrate-v1-library", arguments: migrateArguments(f), environment: env)
        let reports = try FileManager.default.contentsOfDirectory(at: f.report, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("migration_report-") }
        let report = try JSONDecoder().decode(MigrationReport.self, from: Data(contentsOf: try #require(reports.first)))
        let p12 = report.findings.filter { $0.check == "P12" }
        #expect(p12.first { $0.subject == "Backup folder" }?.severity == .info)
        #expect(p12.first { $0.subject == "Rules Book" }?.severity == .warning)
    }

    @MainActor
    @Test("the outside places come from the settings the app uses, and unconfigured ones are still listed")
    func externalPlacesFromSettings() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let store = LibrarySettingsStore(settingsURL: f.base.appending(path: "settings/library_settings.json"), isolation: nil)
        var settings = LibrarySettings.default
        settings.backupPath = f.base.appending(path: "backups").path
        try store.save(settings)
        let items = LibraryMigrationRunner.externalItemsLikeTheApp(settingsStore: store)
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.path) })
        #expect(byName["Backup folder"] == settings.backupPath)
        #expect(byName["Pending import queue"] == f.base.appending(path: "settings/pending_imports.json").path)
        #expect(byName["Library settings"] == store.settingsURL.path)
        #expect(byName.keys.contains("Rules Book"))
    }

    @Test("an unknown, repeated or incomplete word stops every mode before anything is read or written (#1010)", arguments: [
        ["--source"], ["--sorce", "x"], ["--source", "x", "--source", "y"], ["extra"], ["--Target", "x"], ["--inbox-agent"],
    ])
    func wordsAreChecked(words: [String]) throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let before = try FileManager.default.subpathsOfDirectory(atPath: f.base.path).sorted()
        for mode in LibraryMigrationRunner.modes {
            do {
                _ = try LibraryMigrationRunner.execute(mode: mode, arguments: [mode] + words, environment: environment(f))
                Issue.record("accepted: \(mode) \(words)")
            } catch { #expect(error.localizedDescription.contains("Usage: \(mode)"), "\(error.localizedDescription)") }
        }
        #expect(try FileManager.default.subpathsOfDirectory(atPath: f.base.path).sorted() == before)
    }
}
