import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("WP8 leases, guard, root switch and rollback", .rulesGlobalState)
struct MigrationLeaseRollbackTests {
    typealias M = MigrationTestSupport
    struct Crash: Error {}

    private func migrated(_ f: M.Fixture) throws -> MigrationSession {
        let session = f.session()
        try session.freeze(); _ = try session.preflight(); try session.build()
        return try M.writeTombstone(f, after: session)
    }

    @Test("two locks coexist: the frozen source stays read-only for other instances while the copy is writable")
    func twoLocks() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let session = f.session(); defer { session.abandon() }
        try session.freeze(); _ = try session.preflight(); try session.build()
        let otherInstance = LibraryWriteLease(lockDirectory: f.leases)
        if case .readOnly = otherInstance.acquire(rootURL: f.source) {} else { Issue.record("another SpinLab could write the frozen source") }
        let app = LibraryWriteLease(lockDirectory: f.base.appending(path: "target-leases"))
        #expect(LibraryMigrationGuard.acquire(app, rootURL: f.target) == .writable)
        app.release()
    }

    @Test("a source open elsewhere refuses the migration before anything is written")
    func sourceInUse() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let holder = LibraryWriteLease(lockDirectory: f.leases)
        #expect(holder.acquire(rootURL: f.source) == .writable)
        defer { holder.release() }
        let session = f.session()
        #expect(throws: MigrationError.sourceInUse) { try session.freeze() }
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
    }

    @Test("the open-path guard applies to a migrated source and to a sentinel copy, and not to the builder itself")
    func guardScope() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        _ = try migrated(f)
        let reader = LibraryWriteLease(lockDirectory: f.base.appending(path: "app-leases"))
        if case let .readOnly(reason) = LibraryMigrationGuard.acquire(reader, rootURL: f.source) {
            #expect(reason.contains(f.target.path))
        } else { Issue.record("a migrated source was writable") }
        reader.release()
        // the builder wrote into a sentinel-marked folder, which the guard alone would have refused
        let g = try M.makeFixture(); defer { g.cleanup() }
        let session = g.session(); defer { session.abandon() }
        try session.freeze(); _ = try session.preflight()
        #expect(try session.build().sources.count == 3)
    }

    @Test("the migrated Library works afterwards: a WP0 backup of it verifies")
    func postMigrationBackup() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        _ = try migrated(f)
        let lease = LibraryWriteLease(lockDirectory: f.base.appending(path: "app-leases"))
        #expect(LibraryMigrationGuard.acquire(lease, rootURL: f.target) == .writable)
        defer { lease.release() }
        let backups = f.base.appending(path: "backups")
        let service = LibraryV2BackupService(lease: lease)
        let backup = try service.createBackup(rootURL: f.target, backupDirectory: backups)
        _ = try service.verifyBackup(at: backup)
    }

    @Test("root switch creates a working bookmark, keeps the other settings, and rollback restores them whole")
    func rootSwitch() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.target, withIntermediateDirectories: true)
        var settings = LibrarySettings.default
        settings.rootPath = f.source.path
        settings.backupPath = f.base.appending(path: "backup-folder").path
        settings.allowedBatchPrefixes = ["PN"]
        settings.registryInternalPath = f.base.appending(path: "registry/internal.xlsx").path
        settings.registrySourcePath = f.base.appending(path: "registry/source.xlsx").path
        settings.obsidianExperimentVaultPath = f.base.appending(path: "vault").path
        settings.webLibraryRepoPath = f.base.appending(path: "web-repo").path
        let switched = try LibraryRootSwitch.switchRoot(settings: settings, to: f.target)
        // Everything except the root and its bookmark is carried over unchanged (Registry, Obsidian, Web Library, backup).
        var expectedOthers = switched
        expectedOthers.rootPath = settings.rootPath
        expectedOthers.rootBookmarkData = settings.rootBookmarkData
        #expect(expectedOthers == settings)
        #expect(switched.rootPath == f.target.path)
        let bookmark = try #require(switched.rootBookmarkData)
        var stale = false
        let resolved = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        #expect(resolved.standardizedFileURL.path == f.target.standardizedFileURL.path)
        #expect(switched.backupPath == settings.backupPath)
        #expect(switched.allowedBatchPrefixes == ["PN"])
        #expect(LibraryRootSwitch.rollback(to: settings) == settings)
        #expect(throws: MigrationError.self) {
            _ = try LibraryRootSwitch.switchRoot(settings: settings, to: f.target, makeBookmark: { _ in throw MigrationError.bookmarkFailed("x") })
        }
        var overlapping = settings
        overlapping.backupPath = f.target.appending(path: "backups").path
        #expect(throws: MigrationError.self) { _ = try LibraryRootSwitch.switchRoot(settings: overlapping, to: f.target) }
    }

    @Test("rollback without new writes restores the source and makes the copy read-only")
    func rollbackClean() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let before = try M.snapshot(f.source)
        _ = try migrated(f)
        let outcome = try MigrationRollback.run(sourceRoot: f.source, targetRoot: f.target, frozenLease: LibraryWriteLease(lockDirectory: f.leases), targetLease: f.copyLease())
        #expect(outcome.writesAfterSwitch == [])
        #expect(try M.snapshot(f.source) == before)
        #expect(LibraryMigrationGuard.blockReason(rootURL: f.source) == nil)
        #expect(LibraryMigrationGuard.blockReason(rootURL: f.target) != nil)
    }

    @Test("rollback with writes made after the switch lists them and keeps the copy")
    func rollbackWithWrites() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let session = try migrated(f)
        let newFile = f.target.appending(path: "records/samples/\(f.uidA)/added-after-switch.txt")
        try Data("new".utf8).write(to: newFile)
        let outcome = try MigrationRollback.run(sourceRoot: f.source, targetRoot: f.target, frozenLease: LibraryWriteLease(lockDirectory: f.leases), targetLease: f.copyLease())
        #expect(outcome.writesAfterSwitch.contains("added: records/samples/\(f.uidA)/added-after-switch.txt"))
        #expect(FileManager.default.fileExists(atPath: newFile.path))
        let record = MigrationReport.postSwitchWritesURL(directory: f.report, migrationID: session.migrationID)
        #expect(FileManager.default.fileExists(atPath: record.path))
    }

    @Test("a crash at each rollback step is safe and the rerun finishes; both Libraries are never writable together")
    func rollbackCrashes() throws {
        for point in [MigrationFaultPoint.rollbackBeforeTargetTombstone, .rollbackAfterTargetTombstone, .rollbackAfterSourceTombstoneRemoved] {
            let f = try M.makeFixture(); defer { f.cleanup() }
            _ = try migrated(f)
            #expect(throws: Crash.self) {
                _ = try MigrationRollback.run(
                    sourceRoot: f.source, targetRoot: f.target, frozenLease: LibraryWriteLease(lockDirectory: f.leases), targetLease: f.copyLease(),
                    faultHook: { if $0 == point { throw Crash() } }
                )
            }
            let both = LibraryMigrationGuard.blockReason(rootURL: f.source) == nil && LibraryMigrationGuard.blockReason(rootURL: f.target) == nil
            #expect(!both)
            _ = try MigrationRollback.run(sourceRoot: f.source, targetRoot: f.target, frozenLease: LibraryWriteLease(lockDirectory: f.leases), targetLease: f.copyLease())
            #expect(LibraryMigrationGuard.blockReason(rootURL: f.source) == nil)
            #expect(LibraryMigrationGuard.blockReason(rootURL: f.target) != nil)
        }
    }

    @Test("rollback refuses while the copy is open in a running SpinLab, and nothing is changed")
    func rollbackRefusedWhileCopyOpen() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        _ = try migrated(f)
        let app = f.copyLease()
        #expect(LibraryMigrationGuard.acquire(app, rootURL: f.target) == .writable)
        defer { app.release() }
        #expect(throws: MigrationError.copyInUse) {
            _ = try MigrationRollback.run(sourceRoot: f.source, targetRoot: f.target, frozenLease: LibraryWriteLease(lockDirectory: f.leases), targetLease: f.copyLease())
        }
        #expect(!FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.target).path))
        #expect(FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path))
        app.release()
        _ = try MigrationRollback.run(sourceRoot: f.source, targetRoot: f.target, frozenLease: LibraryWriteLease(lockDirectory: f.leases), targetLease: f.copyLease())
        #expect(LibraryMigrationGuard.blockReason(rootURL: f.source) == nil)
    }

    @Test("rollback of a source that was never migrated is refused")
    func rollbackRefused() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        #expect(throws: MigrationError.self) {
            _ = try MigrationRollback.run(sourceRoot: f.source, targetRoot: f.target, frozenLease: LibraryWriteLease(lockDirectory: f.leases), targetLease: f.copyLease())
        }
    }

    @Test("the command-line switch stores the old settings in the report folder and rollback restores them whole")
    func settingsStoreRoundTrip() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.target, withIntermediateDirectories: true)
        let store = LibrarySettingsStore(settingsURL: f.base.appending(path: "settings/library_settings.json"), isolation: nil)
        var original = LibrarySettings.default
        original.rootPath = f.source.path
        original.allowedBatchPrefixes = ["PN"]
        try store.save(original)
        try LibraryRootSwitch.apply(newRoot: f.target, reportDirectory: f.report, store: store)
        #expect(store.load().rootPath == f.target.path)
        #expect(store.load().allowedBatchPrefixes == ["PN"])
        #expect(try LibraryRootSwitch.restore(reportDirectory: f.report, store: store))
        #expect(store.load().rootPath == f.source.path)
        #expect(try !LibraryRootSwitch.restore(reportDirectory: f.base.appending(path: "empty"), store: store))
    }

    @Test("switching the root leaves the Rules Book where it is and still loadable")
    func rulesBookStaysValid() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.target, withIntermediateDirectories: true)
        try withTempRulesBook { paths, _ in
            let pathsBefore = RuleLoader.currentBookPaths
            let bookBefore = try M.snapshot(paths.configDirectoryURL)
            let rulesBefore = RuleLoader.shared.reloadCached().ruleSetFingerprint
            let store = LibrarySettingsStore(settingsURL: f.base.appending(path: "settings/library_settings.json"), isolation: nil)
            var original = LibrarySettings.default
            original.rootPath = f.source.path
            try store.save(original)
            try LibraryRootSwitch.apply(newRoot: f.target, reportDirectory: f.report, store: store)
            #expect(RuleLoader.currentBookPaths?.configDirectoryURL == pathsBefore?.configDirectoryURL)
            #expect(try M.snapshot(paths.configDirectoryURL) == bookBefore)
            #expect(RuleLoader.shared.reloadCached().ruleSetFingerprint == rulesBefore)
        }
    }
}
