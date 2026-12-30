import Foundation
import os
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

// Limit simultaneous fixtures competing for the global commit lock. The writer test still races a real thread.
/// WP0 — writers that run while a backup is taken, crashes between its steps, and tampering.
@Suite("WP0: backup under concurrent writes, crashes and tampering", .isolatedWriteLease, .serialized)
struct V2BackupConcurrencyTests {
    typealias S = V2BackupTestSupport

    @Test("Service commits issued during the backup wait for the lock; the snapshot passes every check")
    func serviceWritersAreSerialized() throws {
        let file = try S.T.writeFixture(seed: 11)
        let lib = try S.makeRichLibrary(withPending: false)
        var writing = false
        // If the worker stalls, leave its private files for the process reaper.
        defer { if !writing { lib.cleanup() } }
        let service = lib.service()
        let lease = LibraryWriteLease.testScoped
        let attempted = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let outcome = OSAllocatedUnfairLock(initialState: Result<AssetIngestResult, Error>?.none)

        service.faultHook = { point in
            guard point == .beforeManifest else { return }
            try #require(!writing)
            writing = true
            Thread.detachNewThread {
                defer { finished.signal() }
                let result = Result {
                    let lock = LibraryAssetService.commitLock
                    let acquired = lock.try()
                    if acquired { lock.unlock() }
                    attempted.signal()
                    try #require(!acquired, "the backup must own the commit lock")
                    return try LibraryWriteLease.$testScoped.withValue(lease) {
                        try S.T.ingest(lib.scenario, file: file, target: lib.scenario.uidA)
                    }
                }
                outcome.withLock { $0 = result }
            }
            // Wait only for the probe. The commit cannot finish until createBackup releases the lock.
            try #require(attempted.wait(timeout: .now() + 10) == .success)
        }

        let backup = Result { try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory) }
        if writing {
            try #require(finished.wait(timeout: .now() + 30) == .success)
            writing = false
        }
        let snapshot = try backup.get()
        let result = try #require(outcome.withLock { $0 })
        let sourceID = try result.get().sourceID
        _ = try service.verifyBackup(at: snapshot)
        let sql = "SELECT COUNT(*) FROM assets WHERE asset_id = '\(sourceID)' AND status = 'ready';"
        #expect(try S.scalar(snapshot.appending(path: "_spinlab/library.sqlite"), sql) == 0)
        #expect(try S.scalar(lib.root.appending(path: "_spinlab/library.sqlite"), sql) == 1)
    }

    @Test(
        "A writer that bypasses the commit lock and keeps writing for every retry: the backup fails and no snapshot appears",
        arguments: ["records/batches", "_spinlab"]
    )
    func persistentUnlockedWriterFails(folder: String) throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let service = lib.service()
        var writes = 0
        service.faultHook = { point in
            guard point == .afterFileCopy else { return }
            writes += 1
            try Data("w\(writes)".utf8).write(to: lib.root.appending(path: "\(folder)/stray-\(writes).json"))
        }
        #expect(throws: V2BackupError.unstableLibrary) {
            _ = try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        }
        #expect(writes == LibraryV2BackupService.maxCopyAttempts)
        #expect(service.listBackups(in: lib.backupDirectory).isEmpty && S.partials(in: lib.backupDirectory).isEmpty)
    }

    @Test("A writer that stops after a few writes: either a failure, or a snapshot that passes every check")
    func finiteUnlockedWriter() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let service = lib.service()
        var writes = 0
        service.faultHook = { point in
            guard point == .afterFileCopy, writes < 2 else { return }
            writes += 1
            try Data("w\(writes)".utf8).write(to: lib.root.appending(path: "records/batches/stray-\(writes).txt"))
        }
        let snapshot = try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        let manifest = try service.verifyBackup(at: snapshot)
        // The retry ran after the writer stopped, so the snapshot equals the Library as it is now.
        let now = try S.fileSet(lib.root).filter { !$0.hasPrefix("_spinlab/library.sqlite-") }
        #expect(Set(manifest.files.map(\.path)).symmetricDifference(now).isEmpty)
    }

    @Test("A crash at every step leaves no snapshot that looks complete and the previous one untouched")
    func crashAtEveryStep() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let good = try lib.service().createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        let points: [V2BackupFaultPoint] = [.afterDatabaseSnapshot, .duringFileCopy, .afterFileCopy, .beforeManifest, .afterManifest, .beforePromote]
        for point in points {
            let service = lib.service()
            service.faultHook = { if $0 == point { throw S.T.Crash() } }
            #expect(throws: S.T.Crash.self) { _ = try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory) }
            #expect(service.listBackups(in: lib.backupDirectory) == [good], "\(point)")
            #expect(S.partials(in: lib.backupDirectory).count == 1, "\(point)")
            _ = try service.verifyBackup(at: good)
        }
        // A crash right after the rename: the new snapshot is complete and valid.
        let late = lib.service()
        late.faultHook = { if $0 == .afterPromote { throw S.T.Crash() } }
        #expect(throws: S.T.Crash.self) { _ = try late.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory) }
        let listed = late.listBackups(in: lib.backupDirectory)
        #expect(listed.count == 2)
        for snapshot in listed { _ = try late.verifyBackup(at: snapshot) }
        #expect(S.partials(in: lib.backupDirectory).isEmpty, "the run that started cleaned the older partial")
    }

    @Test("One changed byte, a deleted file or an edited manifest fails verification and restore, naming the file")
    func tamperingIsDetected() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let service = lib.service()
        let manifest = try service.verifyBackup(at: try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory))
        let target = try #require(manifest.files.first { $0.path.hasSuffix("payload.bin") })

        func freshCopy() throws -> URL {
            let snapshot = try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
            return snapshot
        }
        func assertFails(_ snapshot: URL, mentions fragment: String) throws {
            do { _ = try service.verifyBackup(at: snapshot); Issue.record("verification passed on a tampered snapshot") } catch let V2BackupError.verificationFailed(problems) {
                #expect(problems.contains { $0.contains(fragment) }, "\(problems)")
            }
            let restoreTarget = S.tempDirectory("tampered")
            defer { try? FileManager.default.removeItem(at: restoreTarget) }
            #expect(throws: V2BackupError.self) { _ = try service.restore(backupURL: snapshot, to: restoreTarget) }
            #expect(!FileManager.default.fileExists(atPath: restoreTarget.path))
        }

        let flipped = try freshCopy()
        var bytes = try Data(contentsOf: flipped.appending(path: target.path))
        bytes[0] ^= 0xFF
        try bytes.write(to: flipped.appending(path: target.path))
        try assertFails(flipped, mentions: target.path)

        let removed = try freshCopy()
        try FileManager.default.removeItem(at: removed.appending(path: target.path))
        try assertFails(removed, mentions: target.path)

        let edited = try freshCopy()
        let manifestURL = edited.appending(path: V2BackupManifest.fileName)
        var changed = try JSONDecoder().decode(V2BackupManifest.self, from: Data(contentsOf: manifestURL))
        changed.files[0].sha256 = String(repeating: "0", count: 64)
        try JSONEncoder().encode(changed).write(to: manifestURL)
        try assertFails(edited, mentions: changed.files[0].path)

        let extra = try freshCopy()
        try Data("x".utf8).write(to: extra.appending(path: "records/batches/extra.txt"))
        try assertFails(extra, mentions: "records/batches/extra.txt")
    }

    @Test("A restore that cannot be reconciled removes what it copied")
    func failedRestoreLeavesNothing() throws {
        let lib = try S.makeRichLibrary(withPending: false)
        defer { lib.cleanup() }
        let service = lib.service()
        let snapshot = try service.createBackup(rootURL: lib.root, backupDirectory: lib.backupDirectory)
        // Damage the registered payload in the snapshot but keep the manifest consistent with the damage:
        // the snapshot then passes the manifest check and only the asset-registration check can catch it.
        var manifest = try service.readManifest(at: snapshot)
        let index = try #require(manifest.files.firstIndex { $0.path.hasSuffix("payload.bin") })
        let url = snapshot.appending(path: manifest.files[index].path)
        try Data("different".utf8).write(to: url)
        manifest.files[index] = V2BackupFileEntry(
            path: manifest.files[index].path, size: 9, sha256: try V2BackupTree.sha256Hex(of: url)
        )
        let encoder = JSONEncoder()
        try encoder.encode(manifest).write(to: snapshot.appending(path: V2BackupManifest.fileName))
        let target = S.tempDirectory("failed-restore")
        defer { try? FileManager.default.removeItem(at: target) }
        #expect(throws: V2BackupError.self) { _ = try service.restore(backupURL: snapshot, to: target) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }
}
