import Foundation
import os
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// The backup of the whole Library, by hand and daily, and its restore.
@Suite("Library backup and restore", .isolatedWriteLease, .serialized)
struct V2BackupTests {
    typealias F = V2BackupFixture

    // MARK: What it contains

    @Test("Every file of the Library is in the snapshot, measurement data included")
    func contents() throws {
        let f = try F.make(); defer { f.cleanup() }
        let files = try f.service.verifyBackup(at: f.createBackup()).files
        #expect(try Set(files.map(\.path)) == Set(F.contents(f.root).keys).union(["_spinlab/library.sqlite"]))
        #expect(files.filter { $0.path.hasSuffix("/payload.bin") }.count == 4, "three originals and the unfinished import")
        #expect(files.filter { $0.path.hasSuffix("/\(MeasurementTableCodec.valuesFile)") }.count == 2 && files.contains { $0.path.hasSuffix("/photo.jpg") })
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

    @Test("The backup alone gives back the whole Library: the same files byte for byte, readable data, IDs unchanged")
    func restoreWholeLibrary() throws {
        let f = try F.make(); defer { f.cleanup() }
        let original = try F.contents(f.root)
        let snapshot = try f.createBackup()
        try FileManager.default.removeItem(at: f.measured)
        let restored = f.base.appending(path: "restored", directoryHint: .isDirectory)
        try f.service.restore(backupURL: snapshot, to: restored)

        var now = try F.contents(restored)
        #expect(now.removeValue(forKey: LibraryV2BackupService.restoredMarkerPath) != nil)
        #expect(now == original)
        #expect(LibraryLayoutRouter.resolve(rootURL: restored) == .v2)

        // The restored Library works: the unfinished import is rolled back and the data of both channels reads as before.
        let service = LibraryAssetService(libraryStore: LibraryStore())
        #expect(try service.recoverPendingOperations(rootURL: restored).abortedOperations.count == 1)
        let tables = try V2BackupSQLite.query(
            at: LibraryAssetDatabase.databaseURL(rootURL: restored),
            sql: "SELECT asset_id FROM assets WHERE kind = 'dataset' AND format = '\(MeasurementTableCodec.format)' AND status = 'ready';"
        ).compactMap(\.first).compactMap { $0 }
        let values = try tables.map { try P2a.longitudinalResistance(service.resolveMeasurementInput(datasetID: $0, rootURL: restored)) }
        #expect(values.contains(["ch1": [1, 2, 3]]) && values.contains(["ch2": [120.5, 45.25, 80]]))
        #expect(try LibraryStore().sampleRecords.read(in: LibraryStore().v2SampleDirectoryURL(restored, sampleUID: f.env.s.uidA)).batchId == "PN501")
        _ = try f.service.verifyBackup(at: snapshot)
    }

    @Test("A v7.67 snapshot, which leaves measurement files out, is never listed or deleted, and restoring it is refused with the reason")
    func snapshotWithoutMeasurementFiles() throws {
        let f = try F.make(); defer { f.cleanup() }
        let old = f.backups.appending(path: "spinlab-catalogue-20261231T100000000Z", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: f.createBackup(), to: old)
        var manifest = try f.service.readManifest(at: old)
        manifest.formatVersion = 2
        try JSONEncoder().encode(manifest).write(to: old.appending(path: V2BackupManifest.fileName))

        for _ in 0..<4 { _ = try f.createBackup() }
        #expect(FileManager.default.fileExists(atPath: old.path) && f.service.listBackups(in: f.backups).count == 4)
        let restored = f.base.appending(path: "restored", directoryHint: .isDirectory)
        #expect { try f.service.restore(backupURL: old, to: restored) } throws: { $0.localizedDescription.contains("leaves out the measurement files") }
        #expect(!FileManager.default.fileExists(atPath: restored.path))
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
        let stored = try V2BackupSQLite.query(at: LibraryAssetDatabase.databaseURL(rootURL: snapshot), sql: "SELECT asset_id FROM assets;")
        #expect(stored.contains([added.sourceID]))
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
        try f.service.verifyBackup(at: f.createBackup())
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
        /// Other suites take the same lock for moments, so a probe that expects it to be free waits for it.
        func probe(waiting seconds: TimeInterval) {
            let probed = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                let acquired = LibraryAssetService.commitLock.lock(before: Date(timeIntervalSinceNow: seconds))
                if acquired { LibraryAssetService.commitLock.unlock() }
                free.withLock { $0.append(acquired) }
                probed.signal()
            }
            probed.wait()
        }
        files.onMove = { probe(waiting: 30) }
        service.afterFileCopy = { probe(waiting: 0) }
        try service.createBackup(rootURL: f.root, backupDirectory: f.backups)
        let seen = free.withLock { $0 }
        #expect(seen == [false, true], "after the copy, then before the name")
    }

    @Test("A second backup that starts while the first is copying waits for it: both finish and are complete")
    func overlappingRuns() throws {
        let f = try F.make(); defer { f.cleanup() }
        let started = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        let second = f.service
        let outcome = OSAllocatedUnfairLock<Result<URL, any Error>?>(initialState: nil)
        let files = WatchedFileManager()
        var isFirstCopy = true
        files.onCopy = { _ in
            guard isFirstCopy else { return }
            isFirstCopy = false
            Thread.detachNewThread {
                started.signal()
                let result = Result { try second.createBackup(rootURL: f.root, backupDirectory: f.backups) }
                outcome.withLock { $0 = result }
                finished.signal()
            }
            _ = started.wait(timeout: .now() + 10)
            // The second writer must still be waiting for the first.
            #expect(finished.wait(timeout: .now() + 1) == .timedOut)
        }
        let first = try LibraryV2BackupService(lease: f.lease, fileManager: files)
            .createBackup(rootURL: f.root, backupDirectory: f.backups)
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

    @Test("A Library that changes during the copy, or a failure there, leaves no snapshot; pre-existing partials survive refusal and success")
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
        let project = f.backups.appending(path: ".partial-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let sentinels = [partial.appending(path: "old"), project.appending(path: "work"), f.backups.appending(path: ".partial-download")]
        for file in sentinels { try Data("keep".utf8).write(to: file) }
        let full = f.service
        full.importantUsageCapacity = { _ in 10 }
        #expect(throws: V2BackupError.self) { try full.createBackup(rootURL: f.root, backupDirectory: f.backups) }
        for file in sentinels { #expect((try? Data(contentsOf: file)) == Data("keep".utf8)) }
        let retry = f.service
        _ = try retry.sync(rootURL: f.root, backupDirectory: f.backups)
        #expect(retry.notice.contains(".partial-"))
        for file in sentinels { #expect((try? Data(contentsOf: file)) == Data("keep".utf8)) }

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

    @Test("A shared folder keeps separate histories and skips neither unknown nor damaged backups")
    func sharedDestination() throws {
        let a = try F.make(); defer { a.cleanup() }
        let b = try F.make(); defer { b.cleanup() }
        let id = try LibraryIdentityService.ensureLibraryId(rootURL: a.root, libraryStore: a.env.s.store)
        _ = try LibraryIdentityService.ensureLibraryId(rootURL: b.root, libraryStore: b.env.s.store)
        var settings = LibrarySettings.default
        settings.backupPath = a.backups.path
        settings.rootPath = a.root.path
        let first = try a.createBackup()
        let date = LibraryV2BackupService.date(of: first)
        #expect(LibraryBackupEntry.lastBackup(settings: settings) == date)
        settings.rootPath = b.root.path
        #expect(LibraryBackupEntry.lastBackup(settings: settings) == nil)
        let second = try b.service.createBackup(rootURL: b.root, backupDirectory: a.backups)
        #expect(LibraryBackupEntry.lastBackup(settings: settings) == LibraryV2BackupService.date(of: second))
        settings.rootPath = a.root.path
        #expect(LibraryBackupEntry.lastBackup(settings: settings) == date)
        #expect(try a.service.sync(rootURL: a.root, backupDirectory: a.backups) == .unchanged)
        let restored = a.base.appending(path: "restored")
        try a.service.restore(backupURL: first, to: restored)
        #expect(try LibraryIdentityService.readLibraryId(rootURL: restored) == id)

        settings.rootPath = b.root.path
        let file = second.appending(path: V2BackupManifest.fileName)
        var manifest = try b.service.readManifest(at: second)
        manifest.libraryId = nil
        try JSONEncoder().encode(manifest).write(to: file)
        #expect(LibraryBackupEntry.lastBackup(settings: settings) == nil)
        try Data("broken".utf8).write(to: file)
        #expect(LibraryBackupEntry.lastBackup(settings: settings) == nil)
        let retry = b.service
        guard case .created = try retry.sync(rootURL: b.root, backupDirectory: a.backups) else {
            Issue.record("A damaged manifest must not suppress a new backup")
            return
        }
        #expect(retry.notice.contains(second.lastPathComponent))
        #expect(try Data(contentsOf: file) == Data("broken".utf8))
    }

    @Test("Changed backups remain restorable past both the old count and weekly limits")
    func retention() throws {
        let f = try F.make(); defer { f.cleanup() }
        let service = f.service
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        service.now = { clock }
        let created = try (0..<8).map { revision in
            clock.addTimeInterval(revision < 4 ? 60 : 604_800)
            try Data([UInt8(revision)]).write(to: f.root.appending(path: "records/note"))
            return try service.createBackup(rootURL: f.root, backupDirectory: f.backups)
        }
        #expect(service.listBackups(in: f.backups).map(\.lastPathComponent) == created.reversed().map(\.lastPathComponent))
        let restored = f.base.appending(path: "old")
        try service.restore(backupURL: created[0], to: restored)
        #expect(try Data(contentsOf: restored.appending(path: "records/note")) == Data([0]))
    }

    @Test("A read-only instance, too little space, an overlap, and a Library that is not a healthy V2 one refuse and write nothing")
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
        let target = try #require(manifest.files.first { $0.path.hasSuffix("/\(MeasurementTableCodec.valuesFile)") })
        let url = snapshot.appending(path: target.path)
        let restored = f.base.appending(path: "restored", directoryHint: .isDirectory)
        func expectFailure(naming fragment: String) {
            #expect { try f.service.restore(backupURL: snapshot, to: restored) } throws: { error in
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
        // The list does not name the lost file either: only the asset registration can tell.
        var silent = manifest
        silent.files.remove(at: index)
        try writeManifest(silent)
        expectFailure(naming: target.path)
        try bytes.write(to: url)
        try writeManifest(manifest)
        let extra = snapshot.appending(path: "records/batches/extra.txt")
        try Data("x".utf8).write(to: extra)
        expectFailure(naming: "records/batches/extra.txt")
        try FileManager.default.removeItem(at: extra)
        _ = try f.service.verifyBackup(at: snapshot)
    }

    // MARK: Entries

    @MainActor
    @Test("The app's entry uses its own write lease")
    func appEntry() async throws {
        let f = try F.make(); defer { f.cleanup() }
        var settings = LibrarySettings.default
        settings.rootPath = f.root.path
        settings.backupPath = f.backups.path
        let other = LibraryWriteLease(lockDirectory: f.base.appending(path: "lease"))
        #expect(other.acquire(rootURL: f.root) != .writable)
        let refused = await LibraryWriteLease.$testScoped.withValue(other) { await LibraryBackupEntry.backup(settings: settings) }
        #expect(throws: LibraryBackupEntry.Refusal.self) { try refused.get() }
        #expect(!FileManager.default.fileExists(atPath: f.backups.path))

        let done = await LibraryWriteLease.$testScoped.withValue(f.lease) { await LibraryBackupEntry.backup(settings: settings) }
        _ = try done.get()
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
        _ = try LibraryIdentityService.ensureLibraryId(rootURL: f.root, libraryStore: f.env.s.store)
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
        #expect(f.names(in: f.backups).count == 1)
        #expect(store.libraryBackup.message?.contains("unchanged") == true)
        try Data("edited".utf8).write(to: f.root.appending(path: "records/note"))
        await LibraryWriteLease.$testScoped.withValue(f.lease) { store.syncLibraryBackup { _ in "changed" } }?.value
        #expect(f.names(in: f.backups).count == 2)
        let pending = LibraryWriteLease.$testScoped.withValue(f.lease) { store.syncLibraryBackup { _ in "old path" } }
        store.updateLibraryBackupPath(to: f.base.appending(path: "new"))
        await pending?.value
        #expect(store.librarySettings.backupLastSyncedAt == nil && store.libraryBackup.message == nil)
    }

    @MainActor
    @Test("With the app open, one backup is made on each day, when a look finds a new day or a Backup Path that was not set before")
    func onceADay() async throws {
        let f = try F.make(); defer { f.cleanup() }
        let store = LibraryFeatureStore(
            librarySettingsStore: LibrarySettingsStore(settingsURL: f.base.appending(path: "settings.json")),
            libraryStore: LibraryStore(), librarySampleEditService: LibrarySampleEditService()
        )
        _ = try LibraryIdentityService.ensureLibraryId(rootURL: f.root, libraryStore: f.env.s.store)
        store.librarySettings.rootPath = f.root.path
        var waits: [Duration] = [], runs = 0
        let noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        await store.libraryBackup.keepDaily(
            settings: { store.librarySettings },
            backUp: {
                // As when the Backup Path is chosen some time after launch.
                if waits.count == 5 { store.librarySettings.backupPath = f.backups.path }
                guard store.librarySettings.backupPath != nil else { return nil }
                runs += 1
                return LibraryWriteLease.$testScoped.withValue(f.lease) { store.syncLibraryBackup { _ in "now" } }
            },
            onOverdue: { Issue.record("no alert after a backup: \($0)") },
            now: { noon },
            sleep: { waits.append($0); if waits.count > 30 { throw CancellationError() } }
        )
        #expect(waits.first == .seconds(60) && Set(waits.dropFirst()) == [.seconds(3600)])
        #expect(runs == 1 && f.names(in: f.backups).count == 1 && store.libraryBackup.error == nil)
        // Another Backup Path has no backup yet, whatever was made today elsewhere.
        store.librarySettings.backupPath = f.base.appending(path: "other").path
        #expect(LibraryBackupEntry.lastBackup(settings: store.librarySettings) == nil)

        // An unchanged successful check does not advance the last snapshot's date.
        var checks = 0, looks = 0
        await LibraryBackupRun().keepDaily(
            settings: { store.librarySettings },
            lastBackup: { noon.addingTimeInterval(-86_400) },
            backUp: { checks += 1; return Task {} },
            onOverdue: { _ in Issue.record("no alert after verification") },
            now: { noon },
            sleep: { _ in looks += 1; if looks > 3 { throw CancellationError() } }
        )
        #expect(checks == 1)

        // Three days of hourly looks.
        var last: Date? = noon.addingTimeInterval(-86_400), hours = 0, days: [Int] = []
        await LibraryBackupRun().keepDaily(
            settings: { store.librarySettings },
            lastBackup: { last },
            backUp: { last = noon.addingTimeInterval(Double(hours) * 3600); days.append(hours); return nil },
            onOverdue: { _ in Issue.record("no alert without a failure") },
            now: { noon.addingTimeInterval(Double(hours) * 3600) },
            sleep: { _ in hours += 1; if hours > 60 { throw CancellationError() } }
        )
        #expect(days == [1, 12, 36, 60])
    }

    @MainActor
    @Test("Only this run's direct receipt avoids hourly copies for an unidentified Library")
    func unidentifiedLibrary() async throws {
        let f = try F.make(); defer { f.cleanup() }
        let old = try f.createBackup()
        var settings = LibrarySettings.default
        settings.rootPath = f.root.path
        settings.backupPath = f.backups.path
        #expect(LibraryBackupEntry.lastBackup(settings: settings) == nil)
        let run = LibraryBackupRun()
        let today = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600 * 12)
        var looks = 0, attempts = [Int]()
        await run.keepDaily(
            settings: { settings },
            backUp: {
                attempts.append(looks)
                return LibraryWriteLease.$testScoped.withValue(f.lease) {
                    run.start(settings: settings, formatSyncDate: { _ in "now" }, onSuccess: { _ in })
                }
            },
            onOverdue: { Issue.record("unexpected failure: \($0)") },
            now: { today.addingTimeInterval(looks > 3 ? 86_400 : 0) },
            sleep: { _ in looks += 1; if looks > 6 { throw CancellationError() } }
        )
        let versions = f.service.listBackups(in: f.backups)
        #expect(attempts == [1, 4])
        #expect(versions.count == 3 && versions.last == old)
        #expect(LibraryBackupEntry.lastBackup(settings: settings) == nil)
        #expect(LibraryBackupEntry.lastBackup(settings: settings, confirmed: run.confirmation) != nil)
        let alias = f.base.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.backups)
        settings.backupPath = alias.path + "/"
        #expect(LibraryBackupEntry.lastBackup(settings: settings, confirmed: run.confirmation) != nil)
        settings.backupPath = f.base.appending(path: "different").path
        #expect(LibraryBackupEntry.lastBackup(settings: settings, confirmed: run.confirmation) == nil)
        settings.backupPath = f.backups.path
        let latest = try #require(versions.first)
        try Data("broken".utf8).write(to: latest.appending(path: V2BackupManifest.fileName))
        #expect(LibraryBackupEntry.lastBackup(settings: settings, confirmed: run.confirmation) == nil)
    }

    @MainActor
    @Test("Equal timestamps do not share daily checks or alerts across roots and destinations")
    func dailyScope() async throws {
        let a = try F.make(); defer { a.cleanup() }
        let b = try F.make(); defer { b.cleanup() }
        for f in [a, b] { _ = try LibraryIdentityService.ensureLibraryId(rootURL: f.root, libraryStore: f.env.s.store) }
        var settings = LibrarySettings.default
        settings.rootPath = a.root.path
        settings.backupPath = a.backups.path
        let run = LibraryBackupRun()
        var looks = 0, checks = 0, alerts = 0
        await run.keepDaily(
            settings: { settings },
            lastBackup: { .distantPast },
            backUp: {
                checks += 1
                if looks >= 5 { run.error = "failed" }
                return Task {}
            },
            onOverdue: { _ in alerts += 1 },
            sleep: { _ in
                looks += 1
                if looks == 3 { settings.rootPath = b.root.path }
                if looks == 4 { settings.backupPath = b.backups.path }
                if looks == 5 { settings.rootPath = a.root.path }
                if looks == 7 { settings.backupPath = a.backups.path }
                if looks > 7 { throw CancellationError() }
            }
        )
        #expect(checks == 6 && alerts == 2)
    }

    @MainActor
    @Test("A backup that keeps failing is tried once an hour, writes nothing, stays on the page and is announced once for each last backup")
    func failsForDays() async throws {
        let f = try F.make(); defer { f.cleanup() }
        var settings = LibrarySettings.default
        settings.rootPath = f.root.path
        // A file where the backup folder should be, so that every try fails after its first checks.
        try Data("not a folder".utf8).write(to: f.backups)
        settings.backupPath = f.backups.path
        let run = LibraryBackupRun(), launch = Date()
        var hours = 0, runs = 0, alerts: [(hour: Int, text: String)] = [], last: Date? = launch.addingTimeInterval(-36 * 3600)
        await run.keepDaily(
            settings: { settings },
            lastBackup: { last },
            backUp: {
                runs += 1
                return LibraryWriteLease.$testScoped.withValue(f.lease) { run.start(settings: settings, formatSyncDate: { _ in "" }, onSuccess: { _ in }) }
            },
            onOverdue: { alerts.append((hours, $0)) },
            now: { launch.addingTimeInterval(Double(hours) * 3600) },
            sleep: { _ in
                hours += 1
                // A backup by hand at hour 24, after which the tries fail again. At hour 100 the folder is gone.
                if hours == 24 { last = launch.addingTimeInterval(23.5 * 3600) }
                if hours == 100 { last = nil }
                if hours > 120 { throw CancellationError() }
            }
        )
        let looksOnTheDayOfTheBackup = (24...120).filter {
            Calendar.current.isDate(launch.addingTimeInterval(23.5 * 3600), inSameDayAs: launch.addingTimeInterval(Double($0) * 3600)) && $0 < 100
        }.count
        #expect(runs == 120 - looksOnTheDayOfTheBackup, "one try for each look, none in between")
        #expect(alerts.map(\.hour) == [13, 72, 100] && alerts.allSatisfy { $0.text == run.error })
        #expect(run.error?.hasPrefix("Backup failed: ") == true && !run.isRunning)
        #expect(try Data(contentsOf: f.backups) == Data("not a folder".utf8))
    }

    @Test("The restore command restores a snapshot into an empty folder, also one from before v7.67")
    func restoreCommand() throws {
        let f = try F.make(); defer { f.cleanup() }
        let snapshot = try f.createBackup(), manifestURL = snapshot.appending(path: V2BackupManifest.fileName)
        // The list as versions before v7.67 wrote it.
        var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        manifest["libraryId"] = nil
        manifest["externalItems"] = [String]()
        manifest["assetCounts"] = ["assets": 0, "datasets": 0, "plots": 0, "pendingOperations": 0]
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        let target = f.base.appending(path: "restored", directoryHint: .isDirectory)
        let output = try LibraryBackupCommand.execute(
            mode: "--restore-v2-backup", arguments: ["--restore-v2-backup", "--backup", snapshot.path, "--target", target.path],
            environment: .init(settingsStore: LibrarySettingsStore(settingsURL: f.base.appending(path: "settings.json")), isolation: nil)
        )
        #expect(output == "Restored." && LibraryLayoutRouter.resolve(rootURL: target) == .v2)
    }

    @Test("Both markers prevent writes, including unreadable marker contents",
          arguments: ["migration_in_progress.json", "migrated_to.json"])
    func markedRoot(_ name: String) throws {
        let f = try F.make(); defer { f.cleanup() }
        let marker = f.root.appending(path: "_spinlab").appending(path: name)
        try Data("invalid".utf8).write(to: marker)
        let before = try F.contents(f.root)
        let lease = LibraryWriteLease(lockDirectory: f.base.appending(path: "other-locks"))
        defer { lease.release() }
        if case .readOnly = LibraryOpenGuard.acquire(lease, rootURL: f.root) {} else { Issue.record("marker ignored") }
        #expect(throws: (any Error).self) { try lease.ensureWritable(f.root) }
        #expect(try F.contents(f.root) == before)
    }

    @Test("Backup commands reject malformed arguments before touching disk", arguments: [
        ["--target"], ["--sorce", "x"], ["--backup", "x", "--backup", "y"], ["extra"], ["--Target", "x"], ["--inbox-agent"]
    ])
    func strictBackupArguments(words: [String]) {
        for mode in LibraryBackupCommand.modes {
            do {
                _ = try LibraryBackupCommand.execute(mode: mode, arguments: [mode] + words)
                Issue.record("Invalid backup arguments accepted")
            } catch { #expect(error.localizedDescription.contains("Usage:")) }
        }
    }
}
