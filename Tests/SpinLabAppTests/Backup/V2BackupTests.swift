import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

// Limit simultaneous fixtures competing for the global commit lock. The writer test still races a real thread.
/// WP0 — consistent Storage v2 backup and restore (design-11 §6.6.3, WP0 list).
@Suite("WP0: consistent V2 backup and restore", .isolatedWriteLease, .serialized)
struct V2BackupTests {
    typealias S = V2BackupTestSupport

    @Test("Backup -> restore into an empty folder -> reconcile: manifest, integrity_check, every registered file, recoverPending counts")
    func backupRestoreReconcile() throws {
        let lib = try S.makeRichLibrary()
        defer { lib.cleanup() }
        let service = lib.service()
        let snapshot = try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        #expect(snapshot.lastPathComponent.hasPrefix("spinlab-backup-"))
        let manifest = try service.verifyBackup(at: snapshot)
        #expect(manifest.layoutVersion == 2)
        #expect(manifest.assetCounts.datasets == 1 && manifest.assetCounts.plots == 1)
        #expect(manifest.assetCounts.pendingOperations == 1)
        #expect(manifest.files.contains { $0.path == "_spinlab/layout_version.json" })
        #expect(manifest.directories.contains("records/batches"))

        let restoredRoot = S.tempDirectory("restored")
        defer { try? FileManager.default.removeItem(at: restoredRoot) }
        let restored = try service.restore(backupURL: snapshot, to: restoredRoot)
        #expect(restored == manifest)
        #expect(FileManager.default.fileExists(atPath: restoredRoot.appending(path: LibraryV2BackupService.restoredMarkerPath).path))
        #expect(!FileManager.default.fileExists(atPath: restoredRoot.appending(path: V2BackupManifest.fileName).path))
        #expect(LibraryLayoutRouter.resolve(rootURL: restoredRoot).isV2)

        let database = restoredRoot.appending(path: "_spinlab/library.sqlite")
        #expect(try V2BackupSQLite.query(at: database, sql: "PRAGMA integrity_check;").first?.first ?? nil == "ok")
        // Every registered file of every ready asset is present and hashes as registered.
        let db = try #require(try LibraryAssetDatabase.open(rootURL: restoredRoot, createIfMissing: false))
        let ready = try db.query("SELECT storage_rel_path, files_json FROM assets WHERE status = 'ready';")
        #expect(ready.count >= 4)
        for row in ready {
            let files = try JSONDecoder().decode([AssetFileEntry].self, from: Data(try #require(row.string("files_json")).utf8))
            for file in files {
                let data = try Data(contentsOf: restoredRoot.appending(path: "\(try #require(row.string("storage_rel_path")))/\(file.name)"))
                #expect(AssetHashing.sha256Hex(data) == file.sha256 && data.count == file.size)
            }
        }
        // The unfinished operation is recovered by the existing mechanism, and the counts follow the manifest.
        let report = try LibraryAssetService(libraryStore: LibraryStore()).recoverPendingOperations(rootURL: restoredRoot)
        #expect(report.abortedOperations.count == manifest.assetCounts.pendingOperations)
        #expect(try S.scalar(database, "SELECT COUNT(*) FROM asset_operations WHERE state = 'pending';") == 0)
        #expect(try S.scalar(database, "SELECT COUNT(*) FROM assets WHERE kind = 'dataset' AND status = 'ready';") == manifest.assetCounts.datasets)
        #expect(try S.scalar(database, "SELECT COUNT(*) FROM assets WHERE kind = 'plot';") == manifest.assetCounts.plots)
        // The original Library and the snapshot were not touched by the restore.
        _ = try service.verifyBackup(at: snapshot)
    }

    @Test("Raw-value pictures and curves stay out of a snapshot; their record is in it")
    func rawPlotPicturesAreLeftOut() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        for path in [RawPlotStore.indexPath + "/smp_1/src_1.json", RawPlotStore.imagesPath + "/smp_1/src_1/1-1-x.png", "_spinlab/raw_plots/curves/smp_1/src_1.json"] {
            let url = lib.root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        let service = lib.service()
        let manifest = try service.verifyBackup(at: service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory))
        #expect(manifest.files.filter { $0.path.hasPrefix(RawPlotStore.folderPath) }.map(\.path) == [RawPlotStore.indexPath + "/smp_1/src_1.json"])
    }

    @Test("Restore refuses a folder that is not empty and never writes into the original Library")
    func restoreOnlyIntoEmptyFolder() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let service = lib.service()
        let snapshot = try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        let before = try S.fileSet(lib.root)
        #expect(throws: V2BackupError.self) { _ = try service.restore(backupURL: snapshot, to: lib.root) }
        let occupied = S.tempDirectory("occupied")
        defer { try? FileManager.default.removeItem(at: occupied) }
        try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: occupied.appending(path: "keep.txt"))
        #expect(throws: V2BackupError.restoreTargetNotEmpty(occupied.path)) { _ = try service.restore(backupURL: snapshot, to: occupied) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: occupied.path) == ["keep.txt"])
        #expect(try S.fileSet(lib.root) == before)
    }

    @Test("WAL regression: commits that only live in the -wal file are in the snapshot, and the snapshot has no -wal")
    func walCommitsAreInTheSnapshot() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        // A connection that stays open with checkpoints off keeps the new commits in the -wal file.
        let holder = try #require(try LibraryAssetDatabase.open(rootURL: lib.root, createIfMissing: false))
        try holder.execute("PRAGMA wal_autocheckpoint = 0;")
        for seed in 1...3 { try S.T.ingest(lib.scenario, file: try S.T.writeFixture(seed: Float(seed)), target: lib.scenario.uidA) }
        let wal = lib.root.appending(path: "_spinlab/library.sqlite-wal")
        let walSize = (try FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? NSNumber)?.intValue ?? 0
        #expect(walSize > 0, "the fixture must really keep commits in the -wal file")
        let live = try holder.query("SELECT COUNT(*) AS n FROM assets WHERE kind = 'source';").first?.int("n") ?? 0

        let snapshot = try lib.service().createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        let database = snapshot.appending(path: "_spinlab/library.sqlite")
        #expect(Int64(try S.scalar(database, "SELECT COUNT(*) FROM assets WHERE kind = 'source';")) == live)
        let names = try FileManager.default.contentsOfDirectory(atPath: snapshot.appending(path: "_spinlab").path)
        #expect(!names.contains { $0.hasSuffix("-wal") || $0.hasSuffix("-shm") }, "\(names)")
        _ = try lib.service().verifyBackup(at: snapshot)
    }

    @Test("Retention keeps the 3 newest complete snapshots; a .partial folder is never listed and is cleaned by the next run")
    func retentionAndPartials() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let service = lib.service()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        service.now = { clock }
        var created: [URL] = []
        for _ in 0..<4 {
            created.append(try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory))
            clock.addTimeInterval(60)
        }
        let listed = service.listBackups(in: lib.backupDirectory)
        #expect(listed.map(\.lastPathComponent) == created.suffix(3).reversed().map(\.lastPathComponent))
        try FileManager.default.createDirectory(
            at: lib.backupDirectory.appending(path: ".partial-20990101T000000000Z"), withIntermediateDirectories: true
        )
        #expect(service.listBackups(in: lib.backupDirectory).count == 3)
        clock.addTimeInterval(60)
        _ = try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        #expect(S.partials(in: lib.backupDirectory).isEmpty)
    }

    @Test("A zero important-usage estimate still permits a verified snapshot when ordinary free space suffices")
    func zeroEstimateWithFreeSpace() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let service = lib.service()
        service.importantUsageCapacity = { _ in 0 }
        let snapshot = try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        let manifest = try service.verifyBackup(at: snapshot)
        #expect(manifest.assetCounts.datasets == 1)
    }

    @Test("A read-only instance, too little space and a backup folder inside the Library all refuse and write nothing")
    func refusals() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let other = LibraryWriteLease(lockDirectory: lib.leaseDirectory)
        #expect(other.acquire(rootURL: lib.root) != .writable)
        #expect(throws: V2BackupError.notWritableInstance) {
            _ = try lib.service(lease: other).createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        }
        #expect(!FileManager.default.fileExists(atPath: lib.backupDirectory.path))

        let small = lib.service()
        small.importantUsageCapacity = { _ in 10 }
        #expect(throws: V2BackupError.self) { _ = try small.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory) }
        // F-eb02d: a refusal for space creates nothing at the destination, not even its folder.
        #expect(!FileManager.default.fileExists(atPath: lib.backupDirectory.path))

        #expect(throws: V2BackupError.self) {
            _ = try lib.service().createBackup(rootURL: lib.root, backupDirectory: lib.root.appending(path: "backups"))
        }
    }

    @Test("A Library that is not a healthy V2 Library is refused (V1 layout)")
    func refusesNonV2() throws {
        let root = S.tempDirectory("v1")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "batches/PN/PN1"), withIntermediateDirectories: true)
        let leaseDirectory = S.tempDirectory("lease")
        defer { try? FileManager.default.removeItem(at: leaseDirectory) }
        let lease = LibraryWriteLease(lockDirectory: leaseDirectory)
        _ = lease.acquire(rootURL: root)
        #expect(throws: V2BackupError.self) {
            _ = try LibraryV2BackupService(lease: lease).createBackup(rootURL: root, backupDirectory: S.tempDirectory("none"))
        }
    }

    @Test("V1 backup keeps its behaviour: a file-by-file mirror, no snapshot folders")
    func v1BackupUnchanged() throws {
        let root = S.tempDirectory("v1src")
        let backup = S.tempDirectory("v1bak")
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: backup) }
        let batch = root.appending(path: "batches/PN/PN7", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: batch.appending(path: "batch.json"))
        #expect(LibraryStore().syncBackup(from: root, to: backup))
        #expect(FileManager.default.fileExists(atPath: backup.appending(path: "batches/PN/PN7/batch.json").path))
        #expect(!((try FileManager.default.contentsOfDirectory(atPath: backup.path)).contains { $0.hasPrefix("spinlab-backup-") }))
    }

    @MainActor
    @Test("The app's backup entry hands its own write lease to the detached V2 task, and a read-only instance is refused")
    func entryUsesTheCallersLease() async throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let settings = LibrarySettings(
            rootPath: lib.root.path, rootBookmarkData: nil,
            backupPath: lib.backupDirectory.path, backupLastSyncedAt: nil, allowedBatchPrefixes: ["PN"], lastRefreshAt: nil
        )
        let other = LibraryWriteLease(lockDirectory: lib.leaseDirectory)
        #expect(other.acquire(rootURL: lib.root) != .writable)
        let refused = await LibraryWriteLease.$testScoped.withValue(other) {
            await LibraryBackupEntry.backup(settings: settings, store: LibraryStore())
        }
        #expect(throws: LibraryBackupEntry.Refusal.self) { try refused.get() }
        #expect(!FileManager.default.fileExists(atPath: lib.backupDirectory.path))

        let done = await LibraryWriteLease.$testScoped.withValue(lib.lease) {
            await LibraryBackupEntry.backup(settings: settings, store: LibraryStore())
        }
        try done.get()
        #expect(lib.service().listBackups(in: lib.backupDirectory).count == 1)
    }
}
