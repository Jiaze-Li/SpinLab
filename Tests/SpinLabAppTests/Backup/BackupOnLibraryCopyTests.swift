import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// One-off check for #1068, not for main: a backup and a restore with a disposable COPY of a real Library.
/// Prints counts, sizes and, only for a problem, up to ten file names. Writes only below the work folder.
@Suite("Backup on a Library copy", .isolatedWriteLease, .serialized)
struct BackupOnLibraryCopyTests {
    static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["SPINLAB_CHECK_COPY"] != nil))
    func backupAndRestore() throws {
        #expect(try check(
            copy: URL(fileURLWithPath: try #require(Self.environment["SPINLAB_CHECK_COPY"]), isDirectory: true),
            work: URL(fileURLWithPath: try #require(Self.environment["SPINLAB_CHECK_WORK"]), isDirectory: true)
        ))
    }

    @Test("The check itself: passes on a synthetic Library, and notices a file that differs")
    func theCheckItself() throws {
        let f = try V2BackupFixture.make(); defer { f.cleanup() }
        let work = f.base.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let copy = work.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: f.root, to: copy)
        #expect(try check(copy: copy, work: work))
        try FileManager.default.removeItem(at: work.appending(path: "restored"))
        #expect(try !check(copy: copy, work: work) { try Data("x".utf8).write(to: $0.appending(path: "records/extra.json")) })
    }

    private func check(copy: URL, work: URL, afterRestore: (URL) throws -> Void = { _ in }) throws -> Bool {
        try #require(copy.path.hasPrefix(work.path + "/"), "the Library copy must be inside the work folder")
        let lease = LibraryWriteLease(lockDirectory: work.appending(path: "lease", directoryHint: .isDirectory))
        try #require(lease.acquire(rootURL: copy) == .writable); defer { lease.release() }
        let service = LibraryV2BackupService(lease: lease)
        let before = try V2BackupFixture.contents(copy)
        func catalogue(_ root: URL) throws -> [[String?]] {
            try V2BackupSQLite.query(at: LibraryAssetDatabase.databaseURL(rootURL: root), sql: "SELECT asset_id, kind, storage_rel_path, original_filename, files_json, status FROM assets ORDER BY asset_id;")
        }
        let assets = try catalogue(copy)
        let clock = ContinuousClock()
        var snapshot = copy
        let first = try clock.measure { snapshot = try service.createBackup(rootURL: copy, backupDirectory: work.appending(path: "backups")) }
        let manifest = try service.verifyBackup(at: snapshot)
        print("[check] backup: \(manifest.files.count) files, \(manifest.files.reduce(0) { $0 + $1.size } / 1_000_000) MB, \(first)")
        let others = try FileManager.default.contentsOfDirectory(atPath: copy.path).filter { !V2BackupTree.rootFolders.contains($0) && !$0.hasPrefix(".") }
        print("[check] other items at the top of the Library, not in the backup: \(others.isEmpty ? "none" : others.sorted().joined(separator: ", "))")

        let restored = work.appending(path: "restored", directoryHint: .isDirectory)
        let second = try clock.measure { try service.restore(backupURL: snapshot, to: restored) }
        try afterRestore(restored)
        var after = try V2BackupFixture.contents(restored)
        after.removeValue(forKey: LibraryV2BackupService.restoredMarkerPath)
        let different = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        let sameCatalogue = try catalogue(restored) == assets
        let copyUnchanged = try V2BackupFixture.contents(copy) == before
        print("[check] restore: \(different.count) different of \(before.count) files, \(second)")
        print("[check] catalogue: \(assets.count) entries, \(sameCatalogue ? "the same" : "NOT the same"); Library copy \(copyUnchanged ? "unchanged" : "CHANGED") by the backup")
        for path in different.sorted().prefix(10) { print("[check] different: \(path)") }
        let passed = different.isEmpty && sameCatalogue && copyUnchanged && !before.isEmpty
        print("[check] RESULT \(passed ? "PASS" : "FAIL")")
        return passed
    }
}
