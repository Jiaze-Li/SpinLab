import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// Synthetic Storage v2 Libraries for the WP0 backup suites. Temp folders only; never a real Library.
enum V2BackupTestSupport {
    typealias T = AssetTestSupport

    struct RichLibrary {
        let scenario: T.Scenario
        let lease: LibraryWriteLease
        let leaseDirectory: URL
        let backupDirectory: URL
        let datasetID: String
        var root: URL { scenario.root }

        func cleanup() {
            lease.release()
            try? FileManager.default.removeItem(at: scenario.root)
            try? FileManager.default.removeItem(at: leaseDirectory)
            try? FileManager.default.removeItem(at: backupDirectory)
        }

        func service(lease override: LibraryWriteLease? = nil) -> LibraryV2BackupService {
            LibraryV2BackupService(lease: override ?? lease)
        }
    }

    static func tempDirectory(_ label: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "SpinLab_WP0_\(label)_\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// AFM Source/Dataset/Plot, a table Source-only file, a Trash sample and one unfinished (pending) operation.
    static func makeRichLibrary(withPending: Bool = true) throws -> RichLibrary {
        let s = try T.makeScenario()
        let afm = try T.ingest(s, target: s.uidA)
        _ = try s.service.registerDerivedAsset(kind: "plot", inputAssetIDs: afm.datasetIDs, rootURL: s.root)
        let tableFile = try T.writeFixture(name: "table.bin")
        _ = try s.service.ingestAsset(
            sourceFileURL: tableFile, adapter: nil, targetSampleUID: s.uidB, operationID: "table-op", rootURL: s.root
        )
        try markTrashed(sampleUID: s.uidB, root: s.root, store: s.store)
        if withPending {
            let crashing = LibraryAssetService(libraryStore: s.store)
            crashing.faultHook = { if $0 == .ingestBeforeCommit { throw T.Crash() } }
            #expect(throws: T.Crash.self) {
                _ = try crashing.ingestAsset(
                    sourceFileURL: try T.writeFixture(seed: 4), adapter: AFMIBWStandardizationAdapter(),
                    targetSampleUID: s.uidA, operationID: "pending-op", rootURL: s.root
                )
            }
        }
        let leaseDirectory = tempDirectory("lease")
        let lease = LibraryWriteLease(lockDirectory: leaseDirectory)
        #expect(lease.acquire(rootURL: s.root) == .writable)
        return RichLibrary(
            scenario: s, lease: lease, leaseDirectory: leaseDirectory, backupDirectory: tempDirectory("backups"),
            datasetID: afm.datasetIDs[0]
        )
    }

    static func markTrashed(sampleUID: String, root: URL, store: LibraryStore) throws {
        let url = store.v2SampleDirectoryURL(root, sampleUID: sampleUID).appending(path: "sample.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["deletedAt"] = "2026-12-01T00:00:00Z"
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: url)
    }

    static func fileSet(_ root: URL) throws -> Set<String> {
        let listing = try V2BackupTree.list(root: root, fileManager: .default, includeDatabaseFiles: true)
        return Set(listing.files.keys)
    }

    static func scalar(_ database: URL, _ sql: String) throws -> Int {
        Int(try V2BackupSQLite.query(at: database, sql: sql).first?.first.flatMap { $0 } ?? "0") ?? 0
    }

    static func partials(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasPrefix(".partial-") }
    }
}
