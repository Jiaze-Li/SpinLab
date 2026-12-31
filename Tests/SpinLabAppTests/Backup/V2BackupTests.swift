import Foundation
import os
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// The backup of what only the Library has, and the restore that brings the measurement data back from the archive.
@Suite("Library backup and restore", .isolatedWriteLease, .serialized)
struct V2BackupTests {
    typealias F = V2BackupFixture

    // MARK: What it contains

    @Test("Archived originals and Dataset values stay out; everything that exists nowhere else is in, also an original that is not archived")
    func contents() throws {
        let f = try F.make(); defer { f.cleanup() }
        let snapshot = try f.createBackup()
        let manifest = try f.service.verifyBackup(at: snapshot)
        let assets = try V2BackupRegisteredAsset.ready(in: f.root)
        func data(_ name: String) throws -> [String] { try #require(assets.first { $0.fileName == name }).dataFiles.map(\.path) }

        let leftOut = Set(try #require(manifest.leftOut).map(\.path))
        #expect(leftOut == Set(try data("two_RT.dat") + data("map.ibw") + assets.filter { $0.kind == "dataset" }.flatMap(\.dataFiles).map(\.path)))
        #expect(leftOut.count == 5, "two originals, the values of two channels and of one map: \(leftOut)")
        let kept = Set(manifest.files.map(\.path))
        #expect(kept.isSuperset(of: try data("nowhere-else.bin")) && manifest.unarchivedOriginals == 2, "the unfinished import is kept as well")
        #expect(kept.contains { $0.hasSuffix("/photo.jpg") } && kept.contains("_spinlab/library.sqlite"))
        #expect(kept.filter { $0.hasSuffix("/\(MeasurementTableCodec.columnsFile)") }.count == 2, "columns, units, mapping and context stay")
        // Nothing of the Library is unaccounted for.
        #expect(try Set(F.contents(f.root).keys).union(["_spinlab/library.sqlite"]) == kept.union(leftOut))
    }

    @Test("Without archive folders the backup still leaves out only what SpinLab makes again")
    func noArchive() throws {
        let f = try F.make(); defer { f.cleanup() }
        let manifest = try f.service.verifyBackup(at: f.service.createBackup(rootURL: f.root, backupDirectory: f.backups))
        #expect(manifest.unarchivedOriginals == 4 && manifest.leftOut?.count == 3)
    }

    @Test("Dataset values that this SpinLab would make differently stay in the backup")
    func valuesThatCannotBeRemade() throws {
        struct OtherVersion: AssetStandardizationAdapter {
            var adapterID: String { "older@1" }
            func standardize(sourceBytes: Data, originalFileName: String) throws -> [StandardizedDatasetItem] {
                let other = Data(String(decoding: sourceBytes, as: UTF8.self).replacingOccurrences(of: ",20,", with: ",21,").utf8)
                return try PPMSDATStandardizationAdapter().standardize(sourceBytes: other, originalFileName: originalFileName)
            }
        }
        let f = try F.make(); defer { f.cleanup() }
        let made = try f.env.service.ingestAsset(
            sourceFileURL: try f.archived(P2a.ppms(), as: "PN/old.dat"), adapter: OtherVersion(), targetSampleUID: f.env.s.uidA,
            operationID: "older", rootURL: f.root
        )
        let manifest = try f.service.verifyBackup(at: f.createBackup())
        #expect(manifest.files.contains { $0.path.hasPrefix("storage/\(made.datasetIDs[0])/") && $0.path.hasSuffix(MeasurementTableCodec.valuesFile) })
        #expect(manifest.leftOut?.contains { $0.path.hasPrefix("storage/\(made.sourceID)/") } == true)
    }

    @Test("Raw-value pictures and curves stay out of a snapshot; their record is in it")
    func rawPlotPicturesAreLeftOut() throws {
        let f = try F.make(); defer { f.cleanup() }
        for path in [RawPlotStore.indexPath + "/smp_1/src_1.json", RawPlotStore.imagesPath + "/smp_1/src_1/1-1-x.png", RawPlotStore.curvesPath + "/smp_1/src_1.json"] {
            let url = f.root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        let manifest = try f.service.verifyBackup(at: f.createBackup())
        #expect(manifest.files.map(\.path).filter { $0.hasPrefix(RawPlotStore.folderPath) } == [RawPlotStore.indexPath + "/smp_1/src_1.json"])
    }

    // MARK: Restore

    @Test("Backup and archive together give back the whole Library: the same files byte for byte, readable data, IDs unchanged")
    func restoreFromBackupAndArchive() throws {
        let f = try F.make(); defer { f.cleanup() }
        let original = try F.contents(f.root)
        // The archive is locked: its files must not hand their access rules to the Library.
        let locked = f.archive.appending(path: "PT/map.ibw")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: locked.path)
        let snapshot = try f.createBackup()
        let restored = f.base.appending(path: "restored", directoryHint: .isDirectory)
        #expect(try f.service.restore(backupURL: snapshot, to: restored, archiveFolders: [f.archive]).isEmpty)

        var now = try F.contents(restored)
        #expect(now.removeValue(forKey: LibraryV2BackupService.restoredMarkerPath) != nil)
        #expect(now == original)
        #expect(LibraryLayoutRouter.resolve(rootURL: restored).isV2)
        let assets = try V2BackupRegisteredAsset.ready(in: restored)
        let map = try #require(assets.first { $0.fileName == "map.ibw" }?.dataFiles.first)
        #expect(FileManager.default.isWritableFile(atPath: restored.appending(path: map.path).path))

        // The restored Library works: the unfinished import is rolled back and the data of both channels reads as before.
        let service = LibraryAssetService(libraryStore: LibraryStore())
        #expect(try service.recoverPendingOperations(rootURL: restored).abortedOperations.count == 1)
        let tables = assets.filter { $0.kind == "dataset" && $0.format == MeasurementTableCodec.format }
        let values = try tables.map { try P2a.longitudinalResistance(service.resolveMeasurementInput(datasetID: $0.id, rootURL: restored)) }
        #expect(values.contains(["ch1": [1, 2, 3]]) && values.contains(["ch2": [120.5, 45.25, 80]]))
        #expect(try LibraryStore().sampleRecords.read(in: LibraryStore().v2SampleDirectoryURL(restored, sampleUID: f.env.s.uidA)).batchId == "PN501")
        _ = try f.service.verifyBackup(at: snapshot)
    }

    @Test("An original that the archive lost since is named; the rest of the Library is restored")
    func restoreWithoutOneOriginal() throws {
        let f = try F.make(); defer { f.cleanup() }
        let snapshot = try f.createBackup()
        try FileManager.default.removeItem(at: f.archive.appending(path: "PT/map.ibw"))
        let restored = f.base.appending(path: "restored", directoryHint: .isDirectory)
        let missing = try f.service.restore(backupURL: snapshot, to: restored, archiveFolders: [f.archive])
        #expect(missing.count == 2 && missing.contains { $0.archivePath?.hasSuffix("PT/map.ibw") == true }, "\(missing)")
        #expect(try F.contents(f.root).count - 2 == F.contents(restored).count - 1)
    }

    @Test("A whole-Library backup of an earlier version is neither listed nor deleted, and can still be restored")
    func earlierWholeLibraryBackup() throws {
        let f = try F.make(); defer { f.cleanup() }
        let old = f.backups.appending(path: "spinlab-backup-20261230T000000000Z", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: f.backups, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: f.root, to: old)
        for name in f.names(in: old.appending(path: "_spinlab")) where name.hasPrefix("library.sqlite") {
            try FileManager.default.removeItem(at: old.appending(path: "_spinlab/\(name)"))
        }
        try V2BackupSQLite.onlineBackup(from: LibraryAssetDatabase.databaseURL(rootURL: f.root), to: LibraryAssetDatabase.databaseURL(rootURL: old))
        let listing = try V2BackupTree.list(root: old, fileManager: .default, includeDatabaseFiles: true)
        let files = try listing.files.map { path, file in
            ["path": path, "size": file.size, "sha256": try V2BackupTree.sha256Hex(of: old.appending(path: path))] as [String: Any]
        }
        try JSONSerialization.data(withJSONObject: [
            "formatVersion": 1, "createdAtUTC": "2026-12-30T00:00:00Z", "appVersion": "7.65.0", "layoutVersion": 2,
            "directories": listing.directories.sorted(), "files": files, "externalItems": [],
            "assetCounts": ["assets": 0, "datasets": 0, "plots": 0, "pendingOperations": 0]
        ] as [String: Any]).write(to: old.appending(path: V2BackupManifest.fileName))

        for _ in 0...LibraryV2BackupService.retention { _ = try f.createBackup() }
        #expect(!f.service.listBackups(in: f.backups).contains { $0.lastPathComponent == old.lastPathComponent })
        let restored = f.base.appending(path: "restored", directoryHint: .isDirectory)
        #expect(try f.service.restore(backupURL: old, to: restored).isEmpty)
        #expect(try F.contents(restored).count == F.contents(f.root).count + 1)
    }

    @Test("Restore refuses a folder that is not empty")
    func restoreOnlyIntoEmptyFolder() throws {
        let f = try F.make(); defer { f.cleanup() }
        let snapshot = try f.createBackup()
        let before = try F.contents(f.root)
        #expect(throws: V2BackupError.restoreTargetNotEmpty(f.root.path)) { try f.service.restore(backupURL: snapshot, to: f.root) }
        #expect(try F.contents(f.root) == before)
    }

    // MARK: Safety of a run

    @Test("Commits that only live in the -wal file are in the snapshot, and the snapshot has no -wal")
    func walCommitsAreInTheSnapshot() throws {
        let f = try F.make(); defer { f.cleanup() }
        let holder = try #require(try LibraryAssetDatabase.open(rootURL: f.root, createIfMissing: false))
        try holder.execute("PRAGMA wal_autocheckpoint = 0;")
        let added = try F.T.ingest(f.env.s, file: try F.T.writeFixture(seed: 9), target: f.env.s.uidA)
        let snapshot = try f.createBackup()
        #expect(try V2BackupRegisteredAsset.ready(in: snapshot).contains { $0.id == added.sourceID })
        #expect(!f.names(in: snapshot.appending(path: "_spinlab")).contains { $0.hasSuffix("-wal") || $0.hasSuffix("-shm") })
        withExtendedLifetime(holder) {}
    }

    @Test("A Library whose database has no side files, as after copying it, is backed up as well")
    func databaseWithoutSideFiles() throws {
        let f = try F.make(); defer { f.cleanup() }
        do {
            let db = try #require(try LibraryAssetDatabase.open(rootURL: f.root, createIfMissing: false))
            _ = try db.query("PRAGMA wal_checkpoint(TRUNCATE);")
        }
        for suffix in ["-wal", "-shm"] {
            let url = f.root.appending(path: "_spinlab/library.sqlite" + suffix)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        #expect(try f.service.verifyBackup(at: f.createBackup()).leftOut?.count == 5)
    }

    /// Calls `onCopy` before a file is copied and `onMove` before the snapshot gets its name.
    private final class WatchedFileManager: FileManager, @unchecked Sendable {
        var onMove: () -> Void = {}
        var onCopy: (URL) -> Void = { _ in }
        override func moveItem(at source: URL, to destination: URL) throws {
            onMove()
            try super.moveItem(at: source, to: destination)
        }
        override func copyItem(at source: URL, to destination: URL) throws {
            onCopy(destination)
            try super.copyItem(at: source, to: destination)
        }
    }

    @Test("Asset commits wait while the files are copied, and not while the snapshot is checked and named")
    func holdsTheCommitLock() throws {
        let f = try F.make(); defer { f.cleanup() }
        let files = WatchedFileManager()
        let service = LibraryV2BackupService(lease: f.lease, fileManager: files)
        let free = OSAllocatedUnfairLock(initialState: [Bool]())
        let probe = {
            let probed = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                let acquired = LibraryAssetService.commitLock.try()
                if acquired { LibraryAssetService.commitLock.unlock() }
                free.withLock { $0.append(acquired) }
                probed.signal()
            }
            _ = probed.wait(timeout: .now() + 10)
        }
        files.onMove = probe
        service.afterFileCopy = probe
        try service.createBackup(rootURL: f.root, backupDirectory: f.backups)
        let seen = free.withLock { $0 }
        #expect(seen == [false, true], "after the copy, then before the name")
    }

    @Test("A second backup that starts while the first is copying waits for it: both finish and are complete")
    func overlappingRuns() throws {
        let f = try F.make(); defer { f.cleanup() }
        let started = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        let second = f.service
        second.importantUsageCapacity = { _ in started.signal(); return nil }
        let outcome = OSAllocatedUnfairLock<Result<URL, any Error>?>(initialState: nil)
        let files = WatchedFileManager()
        var isFirstCopy = true
        files.onCopy = { _ in
            guard isFirstCopy else { return }
            isFirstCopy = false
            Thread.detachNewThread {
                let result = Result { try second.createBackup(rootURL: f.root, backupDirectory: f.backups, archiveFolders: [f.archive]) }
                outcome.withLock { $0 = result }
                finished.signal()
            }
            _ = started.wait(timeout: .now() + 10)
        }
        let first = try LibraryV2BackupService(lease: f.lease, fileManager: files)
            .createBackup(rootURL: f.root, backupDirectory: f.backups, archiveFolders: [f.archive])
        try #require(finished.wait(timeout: .now() + 10) == .success)
        let other = try #require(outcome.withLock { $0 }).get()
        #expect(f.names(in: f.backups) == [first.lastPathComponent, other.lastPathComponent].sorted())
        for snapshot in [first, other] { try f.service.verifyBackup(at: snapshot) }
    }

    @Test("When something removes the unfinished backup, the message says so and does not blame the Library's file")
    func unfinishedBackupRemoved() throws {
        let f = try F.make(); defer { f.cleanup() }
        let files = WatchedFileManager()
        files.onCopy = { _ in
            for name in f.names(in: f.backups) { try? FileManager.default.removeItem(at: f.backups.appending(path: name)) }
        }
        #expect { try LibraryV2BackupService(lease: f.lease, fileManager: files).createBackup(rootURL: f.root, backupDirectory: f.backups) } throws: {
            let text = $0.localizedDescription
            return text.contains("removed the unfinished backup from the backup folder") && !text.contains("..")
        }
    }

    @Test("A Library that changes during the copy, or a failure there, leaves no snapshot; an interrupted run is cleaned up by the next")
    func interruptedRuns() throws {
        let f = try F.make(); defer { f.cleanup() }
        let good = try f.createBackup()
        let writer = f.service
        writer.afterFileCopy = { try Data("w".utf8).write(to: f.root.appending(path: "records/batches/stray.json")) }
        #expect(throws: V2BackupError.unstableLibrary) { try writer.createBackup(rootURL: f.root, backupDirectory: f.backups) }
        let failing = f.service
        failing.afterFileCopy = { throw F.T.Crash() }
        #expect(throws: F.T.Crash.self) { try failing.createBackup(rootURL: f.root, backupDirectory: f.backups) }
        #expect(f.names(in: f.backups) == [good.lastPathComponent])

        let partial = f.backups.appending(path: LibraryV2BackupService.partialPrefix + "20200101T000000000Z", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        #expect(f.service.listBackups(in: f.backups).map(\.lastPathComponent) == [good.lastPathComponent])
        _ = try f.createBackup()
        #expect(!FileManager.default.fileExists(atPath: partial.path))

        // One that cannot be removed: its name is never used again, so its files cannot get into a backup.
        final class NothingIsRemoved: FileManager, @unchecked Sendable {
            override func removeItem(at url: URL) throws { throw CocoaError(.fileWriteNoPermission) }
        }
        let stuck = LibraryV2BackupService(lease: f.lease, fileManager: NothingIsRemoved())
        stuck.now = { Date(timeIntervalSince1970: 1_577_836_800) } // the time in the folder's name
        try FileManager.default.createDirectory(at: partial.appending(path: "records"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: partial.appending(path: "records/left.json"))
        let next = try stuck.createBackup(rootURL: f.root, backupDirectory: f.backups)
        #expect(next.lastPathComponent == LibraryV2BackupService.snapshotPrefix + "20200101T000000001Z")
        #expect(try !f.service.verifyBackup(at: next).files.contains { $0.path == "records/left.json" })
    }

    @Test("The 3 newest snapshots are kept; a snapshot inside the archive folder does not count as archived data")
    func retention() throws {
        let f = try F.make(); defer { f.cleanup() }
        let service = f.service
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        service.now = { clock }
        // The first run knows no archive and holds every original itself; the later ones must not lean on it.
        let inside = f.archive.appending(path: "backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: f.archive, withIntermediateDirectories: true)
        var created = [try service.createBackup(rootURL: f.root, backupDirectory: inside)]
        try FileManager.default.removeItem(at: f.archive.appending(path: "PT"))
        for _ in 0..<3 {
            clock.addTimeInterval(60)
            created.append(try service.createBackup(rootURL: f.root, backupDirectory: inside, archiveFolders: [f.archive]))
        }
        #expect(service.listBackups(in: inside).map(\.lastPathComponent) == created.suffix(3).reversed().map(\.lastPathComponent))
        #expect(try service.readManifest(at: created[3]).unarchivedOriginals == 3, "the map is no longer archived, so the backup holds it")
    }

    @Test("Daily backups over ten weeks leave the 3 newest and the last one of each of the 4 newest weeks")
    func weeklyRetention() throws {
        let f = try F.make(); defer { f.cleanup() }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        let week = 604_800.0, start = Date(timeIntervalSince1970: 3000 * week)
        func name(_ day: Int) -> String {
            LibraryV2BackupService.snapshotPrefix
                + formatter.string(from: start.addingTimeInterval(Double(day) * 86_400)).replacingOccurrences(of: "-", with: "") + "T120000000Z"
        }
        for day in 0..<70 {
            let folder = f.backups.appending(path: name(day), directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appending(path: V2BackupManifest.fileName))
            f.service.removeExpired(in: f.backups)
        }
        #expect(f.names(in: f.backups) == [48, 55, 62, 67, 68, 69].map(name))
    }

    @Test("A read-only instance, too little space, an unreadable archive folder, an overlap, and a Library that is not a healthy V2 one refuse and write nothing")
    func refusals() throws {
        let f = try F.make(); defer { f.cleanup() }
        let other = LibraryWriteLease(lockDirectory: f.base.appending(path: "lease"))
        #expect(other.acquire(rootURL: f.root) != .writable)
        #expect(throws: V2BackupError.notWritableInstance) {
            try LibraryV2BackupService(lease: other).createBackup(rootURL: f.root, backupDirectory: f.backups)
        }
        let small = f.service
        small.importantUsageCapacity = { _ in 10 }
        #expect(throws: V2BackupError.self) { try small.createBackup(rootURL: f.root, backupDirectory: f.backups) }
        #expect(throws: V2BackupError.self) {
            try f.service.createBackup(rootURL: f.root, backupDirectory: f.backups, archiveFolders: [f.base.appending(path: "unplugged-disk")])
        }
        #expect(throws: V2BackupError.self) { try f.service.createBackup(rootURL: f.root, backupDirectory: f.root.appending(path: "backups")) }
        #expect(!FileManager.default.fileExists(atPath: f.backups.path) && !FileManager.default.fileExists(atPath: f.root.appending(path: "backups").path))

        let v1 = f.base.appending(path: "v1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: v1.appending(path: "batches/PN/PN1"), withIntermediateDirectories: true)
        let lease = LibraryWriteLease(lockDirectory: f.base.appending(path: "lease"))
        #expect(lease.acquire(rootURL: v1) == .writable); defer { lease.release() }
        #expect(throws: V2BackupError.self) { try LibraryV2BackupService(lease: lease).createBackup(rootURL: v1, backupDirectory: f.backups) }
        // Also a V2 Library with a V1 folder beside its records, or with a layout marker that is damaged.
        let oldFolder = f.root.appending(path: "batches", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        #expect(throws: V2BackupError.self) { try f.createBackup() }
        try FileManager.default.removeItem(at: oldFolder)
        let marker = LibraryLayoutRouter.markerURL(at: f.root), healthy = try Data(contentsOf: marker)
        for damaged in ["{\"version\":1}", "not JSON"] {
            try Data(damaged.utf8).write(to: marker)
            #expect(throws: V2BackupError.self) { try f.createBackup() }
        }
        try healthy.write(to: marker)
        #expect(!FileManager.default.fileExists(atPath: f.backups.path))

        // Some volumes report zero for the important-usage estimate although there is space.
        small.importantUsageCapacity = { _ in 0 }
        _ = try small.createBackup(rootURL: f.root, backupDirectory: f.backups)
    }

    @Test("A changed byte, a removed file, an extra file or an edited list fails verification and restore, naming the file")
    func tamperingIsDetected() throws {
        let f = try F.make(); defer { f.cleanup() }
        let snapshot = try f.createBackup()
        let manifest = try f.service.readManifest(at: snapshot)
        let target = try #require(V2BackupRegisteredAsset.ready(in: snapshot).first { $0.fileName == "nowhere-else.bin" }?.dataFiles.first)
        let url = snapshot.appending(path: target.path)
        let restored = f.base.appending(path: "restored", directoryHint: .isDirectory)
        func expectFailure(naming fragment: String) {
            #expect { try f.service.restore(backupURL: snapshot, to: restored, archiveFolders: [f.archive]) } throws: { error in
                guard case let V2BackupError.verificationFailed(problems) = error else { return false }
                return problems.contains { $0.contains(fragment) }
            }
            #expect(!FileManager.default.fileExists(atPath: restored.path))
        }
        func writeManifest(_ manifest: V2BackupManifest) throws {
            try JSONEncoder().encode(manifest).write(to: snapshot.appending(path: V2BackupManifest.fileName))
        }
        let bytes = try Data(contentsOf: url)
        var flipped = bytes
        flipped[0] ^= 0xFF
        try flipped.write(to: url)
        expectFailure(naming: target.path)
        // The list agrees with the damage: only the asset registration can catch it.
        var agreeing = manifest
        let index = try #require(manifest.files.firstIndex(of: target))
        agreeing.files[index].sha256 = try V2BackupTree.sha256Hex(of: url)
        try writeManifest(agreeing)
        expectFailure(naming: target.path)
        try writeManifest(manifest)
        try FileManager.default.removeItem(at: url)
        expectFailure(naming: target.path)
        try bytes.write(to: url)
        // A file that is neither in the backup nor named as left out.
        var silent = manifest
        let dropped = try #require(manifest.leftOut?.first)
        silent.leftOut?.removeFirst()
        try writeManifest(silent)
        expectFailure(naming: dropped.path)
        try writeManifest(manifest)
        let extra = snapshot.appending(path: "records/batches/extra.txt")
        try Data("x".utf8).write(to: extra)
        expectFailure(naming: "records/batches/extra.txt")
        try FileManager.default.removeItem(at: extra)
        _ = try f.service.verifyBackup(at: snapshot)
    }

    // MARK: Entries

    @MainActor
    @Test("The app's entry uses its own write lease and the archive folders of the settings, and says how many originals are not archived")
    func appEntry() async throws {
        let f = try F.make(); defer { f.cleanup() }
        var settings = LibrarySettings.default
        settings.rootPath = f.root.path
        settings.backupPath = f.backups.path
        settings.archiveRootsByPrefix = ["PN": f.archive.path, "PT": f.archive.path]
        let other = LibraryWriteLease(lockDirectory: f.base.appending(path: "lease"))
        #expect(other.acquire(rootURL: f.root) != .writable)
        let refused = await LibraryWriteLease.$testScoped.withValue(other) { await LibraryBackupEntry.backup(settings: settings) }
        #expect(throws: LibraryBackupEntry.Refusal.self) { try refused.get() }
        #expect(!FileManager.default.fileExists(atPath: f.backups.path))

        let done = await LibraryWriteLease.$testScoped.withValue(f.lease) { await LibraryBackupEntry.backup(settings: settings) }
        #expect(try done.get().contains("2 measurement file(s)"))
        #expect(f.service.listBackups(in: f.backups).count == 1)
    }

    @MainActor
    @Test("Pressing Sync Backup again while a backup runs starts no second one; a success leaves no error on the page")
    func pressedTwice() async throws {
        let f = try F.make(); defer { f.cleanup() }
        let store = LibraryFeatureStore(
            librarySettingsStore: LibrarySettingsStore(settingsURL: f.base.appending(path: "settings.json")),
            libraryStore: LibraryStore(), librarySampleEditService: LibrarySampleEditService()
        )
        store.librarySettings.rootPath = f.root.path
        store.librarySettings.backupPath = f.backups.path
        let (first, again) = LibraryWriteLease.$testScoped.withValue(f.lease) {
            (store.syncLibraryBackup { _ in "now" }, store.syncLibraryBackup { _ in "now" })
        }
        #expect(again == nil && store.libraryBackup.isRunning)
        store.libraryBackup.error = "from an earlier run"
        await first?.value
        #expect(f.names(in: f.backups).count == 1 && !store.libraryBackup.isRunning)
        #expect(store.libraryBackup.error == nil && store.libraryBackup.message?.hasPrefix("Backup sync successful at now.") == true)
        await LibraryWriteLease.$testScoped.withValue(f.lease) { store.syncLibraryBackup { _ in "later" } }?.value
        #expect(f.names(in: f.backups).count == 2)
    }

    @MainActor
    @Test("With the app open, one backup is made on each day, soon after launch and then when an hourly look finds a new day")
    func onceADay() async throws {
        let f = try F.make(); defer { f.cleanup() }
        let store = LibraryFeatureStore(
            librarySettingsStore: LibrarySettingsStore(settingsURL: f.base.appending(path: "settings.json")),
            libraryStore: LibraryStore(), librarySampleEditService: LibrarySampleEditService()
        )
        store.librarySettings.rootPath = f.root.path
        store.librarySettings.backupPath = f.backups.path
        var waits: [Duration] = [], runs = 0
        let noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        await store.libraryBackup.keepDaily(
            lastSuccess: { store.librarySettings.backupLastSyncedAt },
            backUp: {
                runs += 1
                return LibraryWriteLease.$testScoped.withValue(f.lease) { store.syncLibraryBackup { _ in "now" } }
            },
            onOverdue: { Issue.record("no alert after a success: \($0)") },
            now: { noon },
            sleep: { waits.append($0); if waits.count > 30 { throw CancellationError() } }
        )
        #expect(waits.first == .seconds(60) && Set(waits.dropFirst()) == [.seconds(3600)])
        #expect(runs == 1 && f.names(in: f.backups).count == 1 && store.libraryBackup.error == nil)

        // Three days of hourly looks, the last success as the app would record it.
        var last: Date? = noon.addingTimeInterval(-86_400), hours = 0, days: [Int] = []
        await LibraryBackupRun().keepDaily(
            lastSuccess: { last },
            backUp: { last = noon.addingTimeInterval(Double(hours) * 3600); days.append(hours); return nil },
            onOverdue: { _ in Issue.record("no alert without a failure") },
            now: { noon.addingTimeInterval(Double(hours) * 3600) },
            sleep: { _ in hours += 1; if hours > 60 { throw CancellationError() } }
        )
        #expect(days == [1, 12, 36, 60])
    }

    @MainActor
    @Test("A backup that keeps failing is tried once an hour, writes nothing, stays on the page and is announced once after two days")
    func failsForDays() async throws {
        let f = try F.make(); defer { f.cleanup() }
        var settings = LibrarySettings.default
        settings.rootPath = f.root.path
        settings.backupPath = f.backups.path
        settings.archiveRootsByPrefix = ["PN": f.base.appending(path: "unplugged-disk").path]
        let run = LibraryBackupRun(), launch = Date()
        var hours = 0, runs = 0, alerts: [(hour: Int, text: String)] = []
        await run.keepDaily(
            lastSuccess: { launch.addingTimeInterval(-36 * 3600) },
            backUp: {
                runs += 1
                return LibraryWriteLease.$testScoped.withValue(f.lease) { run.start(settings: settings, formatSyncDate: { _ in "" }, onSuccess: { _ in }) }
            },
            onOverdue: { alerts.append((hours, $0)) },
            now: { launch.addingTimeInterval(Double(hours) * 3600) },
            sleep: { _ in hours += 1; if hours > 72 { throw CancellationError() } }
        )
        #expect(runs == 72, "one try for each look, none in between")
        #expect(alerts.map(\.hour) == [13] && alerts.first?.text == run.error)
        #expect(run.error?.contains("unplugged-disk") == true && !run.isRunning)
        #expect(f.names(in: f.backups).isEmpty)

        // Never backed up and no Backup Path yet: the page says so, without an alert.
        let unset = LibraryBackupRun()
        var looks = 0
        await unset.keepDaily(
            lastSuccess: { nil }, backUp: { unset.start(settings: .default, formatSyncDate: { _ in "" }, onSuccess: { _ in }) },
            onOverdue: { Issue.record("no alert: \($0)") }, sleep: { _ in looks += 1; if looks > 3 { throw CancellationError() } }
        )
        #expect(unset.error != nil)
    }

    @Test("The restore command searches the folders named with --archive and lists what it could not bring back")
    func restoreCommand() throws {
        let f = try F.make(); defer { f.cleanup() }
        let snapshot = try f.createBackup()
        func run(into name: String, archive: [String]) throws -> String {
            try LibraryMigrationRunner.execute(
                mode: "--restore-v2-backup",
                arguments: ["--restore-v2-backup", "--backup", snapshot.path, "--target", f.base.appending(path: name).path] + archive,
                environment: .init(settingsStore: LibrarySettingsStore(settingsURL: f.base.appending(path: "settings.json")), isolation: nil)
            )
        }
        #expect(try run(into: "a", archive: ["--archive", f.archive.appending(path: "PN").path, "--archive", f.archive.appending(path: "PT").path]) == "Restored.")
        let partly = try run(into: "b", archive: ["--archive", f.archive.appending(path: "PN").path])
        #expect(partly.contains("2 measurement file(s)") && partly.contains("PT/map.ibw") && partly.contains("--archive <folder>"))
    }
}
