import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// A synthetic Storage v2 Library with a personal archive beside it. Temp folders only; never a real Library.
struct V2BackupFixture {
    typealias T = AssetTestSupport

    let env: P2a.Env
    let base: URL
    let lease: LibraryWriteLease
    var root: URL { env.root }
    var backups: URL { base.appending(path: "backups", directoryHint: .isDirectory) }
    var archive: URL { base.appending(path: "archive", directoryHint: .isDirectory) }
    var service: LibraryV2BackupService { LibraryV2BackupService(lease: lease) }

    /// Archived: a two-channel RT file (mapped, one Dataset per channel) and a scan map. In no archive folder: a file
    /// without a Dataset. Also a photo, a Plot record, a Sample in the Trash and one unfinished operation.
    static func make() throws -> V2BackupFixture {
        let base = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Backup_\(UUID().uuidString)", directoryHint: .isDirectory)
        let env = try RTFixtures.makeEnv()
        let lease = LibraryWriteLease(lockDirectory: base.appending(path: "lease", directoryHint: .isDirectory))
        let f = V2BackupFixture(env: env, base: base, lease: lease)
        let s = env.s

        let table = try f.archived(RTFixtures.ppms(), as: "PN/run1/two_RT.dat")
        let source = try s.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: table, targetSampleUID: s.uidA, operationID: "rt",
                context: SourceContextInput(workflowID: "RT", workflowOrigin: .manual, conditions: [:]),
                effectiveChannels: [EffectiveChannel(id: "ch1", device: "30deg"), EffectiveChannel(id: "ch2", device: "60deg")]
            ), rootURL: s.root
        ).sourceID
        #expect(try P2a.standardize(env, source).datasetIDs.count == 2)
        // Same name and size, other content: only the content decides.
        _ = try f.archived(T.fixtureIBW(seed: 5), as: "PN/map.ibw")
        let map = try T.ingest(s, file: try f.archived(T.fixtureIBW(), as: "PT/map.ibw"), target: s.uidA)
        _ = try s.service.registerDerivedAsset(kind: "plot", inputAssetIDs: map.datasetIDs, rootURL: s.root)
        _ = try s.service.ingestAsset(
            sourceFileURL: try T.writeFixture(seed: 3, name: "nowhere-else.bin"), adapter: nil, targetSampleUID: s.uidB,
            operationID: "unarchived", rootURL: s.root
        )
        _ = try SampleAttachmentService(assets: s.service).add(
            SampleAttachmentRequest(sampleUID: s.uidA, data: SampleAttachmentTests.jpeg(), originalFilename: "wafer.jpg", caption: nil, takenAt: nil, originOperationID: nil),
            operationID: "photo", rootURL: s.root
        )
        _ = try s.store.moveSampleToTrash(sample: s.sampleB, rootURL: s.root)
        let crashing = LibraryAssetService(libraryStore: s.store)
        crashing.faultHook = { if $0 == .ingestBeforeCommit { throw T.Crash() } }
        #expect(throws: T.Crash.self) { try crashing.ingestAsset(
            sourceFileURL: try T.writeFixture(seed: 4), adapter: AFMIBWStandardizationAdapter(), targetSampleUID: s.uidA,
            operationID: "unfinished", rootURL: s.root
        ) }
        #expect(lease.acquire(rootURL: s.root) == .writable)
        return f
    }

    func archived(_ data: Data, as path: String) throws -> URL {
        let url = archive.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func cleanup() {
        lease.release()
        P2a.cleanup(env)
        try? FileManager.default.removeItem(at: base)
    }

    func createBackup() throws -> URL { try service.createBackup(rootURL: root, backupDirectory: backups, archiveFolders: [archive]) }

    /// Every file below the Library's own folders except the database, with its SHA-256.
    static func contents(_ root: URL) throws -> [String: String] {
        let files = try V2BackupTree.list(root: root, fileManager: .default, includeDatabaseFiles: false).files.keys
        return try Dictionary(uniqueKeysWithValues: files.map { ($0, try V2BackupTree.sha256Hex(of: root.appending(path: $0))) })
    }

    func names(in directory: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted() }
}
