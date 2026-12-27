import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain
@testable import SpinLabCore

/// Stage 5 storage safety tests covering write-lease enforcement (#923), corrupt sidecar
/// reporting (#925), corrupt-vs-missing-vs-trashed sample records, and MeasurementCatalog
/// JSON decode issue reporting.
@Suite("Stage 5: storage safety", .serialized, .isolatedWriteLease)
struct StorageSafetyTests {
    typealias T = AssetTestSupport

    private func makeSample(uid: String, id: String, batchID: String = "PN1") -> LibrarySample {
        LibrarySample(
            id: id, displayName: id, batchId: batchID,
            substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: ["STO"],
            substrateTags: ["STO"], metadata: [:], numericTags: [:], numericDisplay: [:],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000), sampleUID: uid, origin: "native"
        )
    }

    // MARK: - #923 Write lease enforcement

    @Test("#923: SampleRecordStore.create/remove and BatchRecordStore.removeEmptyFolder refuse read-only lease")
    func writeLeaseEnforcedOnAllMutatingEntries() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-lease-safety-\(UUID().uuidString)", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }

        let sampleDir = root.appending(path: "records/samples/smp_1", directoryHint: .isDirectory)
        let batchDir = root.appending(path: "records/batches/PN_empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)

        LibraryWriteLease.shared.acquire(rootURL: root)
        LibraryWriteLease.shared.restrictToReadOnly(reason: "read-only test lease")
        defer { LibraryWriteLease.shared.release() }

        let store = LibraryStore()
        let sample = makeSample(uid: "smp_1", id: "S1")

        #expect(throws: AppError.self) {
            try store.sampleRecords.create(sample, in: sampleDir)
        }
        #expect(!FileManager.default.fileExists(atPath: sampleDir.appending(path: "sample.json").path))

        #expect(throws: AppError.self) {
            try store.sampleRecords.remove(at: sampleDir)
        }
        #expect(FileManager.default.fileExists(atPath: sampleDir.path))

        #expect(throws: AppError.self) {
            try store.batchRecords.removeEmptyFolder(batchDir)
        }
        #expect(FileManager.default.fileExists(atPath: batchDir.path))
    }

    // MARK: - #925 Corrupt sidecar reporting

    @Test("#925: corrupt sidecar increments failedSidecarCount and surfaces .readFailed in recompute diff")
    func corruptSidecarIsReportedNotSwallowed() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-sidecar-safety-\(UUID().uuidString)", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }

        let sampleDir = root.appending(path: "batches/PN1/S1", directoryHint: .isDirectory)
        let measDir = sampleDir.appending(path: "measurements/RT", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: measDir, withIntermediateDirectories: true)

        let measURL = measDir.appending(path: "scan_300K.dat")
        try Data("T,R\n300,10\n".utf8).write(to: measURL)
        let sidecarURL = measDir.appending(path: "scan_300K.dat.spinlab.json")
        try Data("{not valid json".utf8).write(to: sidecarURL)

        let service = LibrarySidecarService(libraryStore: LibraryStore(), ruleProvider: FixedRules.bundled)
        let loadResult = FixedRules.bundled.loadResult()

        let stats = service.recomputeSidecars(in: sampleDir, sampleKey: "S1", loadResult: loadResult)
        #expect(stats.failedSidecarCount == 1)

        let diff = service.computeRecomputeDiff(rootURL: root)
        #expect(diff.contains { $0.status == .readFailed && $0.sourceFileName == "scan_300K.dat" })

        #expect(service.computeStaleCount(rootURL: root, currentFingerprint: loadResult.ruleSetFingerprint) == 0)
        #expect(service.loadSidecar(atPath: sidecarURL.path) == nil)
    }

    // MARK: - Corrupt vs missing vs trashed sample.json

    @Test("loadDatasetForAnalysis distinguishes active, trashed, corrupt, and missing sample.json")
    func sampleRecordStatesDistinguished() throws {
        let s = try T.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }

        let file = try T.writeFixture(seed: 1, name: "scan.ibw")
        let ingested = try T.ingest(s, file: file, target: s.uidA)
        let datasetID = try #require(ingested.datasetIDs.first)

        // Active sample
        let activeCtx = try s.service.loadDatasetForAnalysis(datasetID: datasetID, codec: AFMDatasetCodec(), rootURL: s.root)
        #expect(!activeCtx.isSampleTrashed)

        // Trashed sample
        try s.store.moveSampleToTrash(sample: s.sampleA, rootURL: s.root)
        let trashedCtx = try s.service.loadDatasetForAnalysis(datasetID: datasetID, codec: AFMDatasetCodec(), rootURL: s.root)
        #expect(trashedCtx.isSampleTrashed)

        // Corrupt sample.json must throw SampleRecordError.unreadable (not report trashed)
        let sampleJSONURL = s.store.v2SampleDirectoryURL(s.root, sampleUID: s.uidA).appending(path: "sample.json")
        try Data("{corrupt".utf8).write(to: sampleJSONURL)
        #expect {
            try s.service.loadDatasetForAnalysis(datasetID: datasetID, codec: AFMDatasetCodec(), rootURL: s.root)
        } throws: { error in
            if case SampleRecordError.unreadable = error { return true }
            return false
        }

        // Missing sample.json must throw SampleRecordError.missing (not report trashed)
        try FileManager.default.removeItem(at: sampleJSONURL)
        #expect {
            try s.service.loadDatasetForAnalysis(datasetID: datasetID, codec: AFMDatasetCodec(), rootURL: s.root)
        } throws: { error in
            if case SampleRecordError.missing = error { return true }
            return false
        }
    }

    // MARK: - MeasurementCatalog decode failure reporting

    @Test("MeasurementCatalog records decodeIssues for corrupt JSON while preserving sibling valid rows")
    func catalogReportsDecodeIssuesWithoutDroppingSiblings() throws {
        let s = try T.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }

        let f1 = try T.writeFixture(seed: 2, name: "good.ibw")
        let f2 = try T.writeFixture(seed: 3, name: "bad_meta.ibw")
        let r1 = try T.ingest(s, file: f1, target: s.uidA)
        let r2 = try T.ingest(s, file: f2, target: s.uidB)
        let d2 = try #require(r2.datasetIDs.first)

        // Corrupt conditions_json for r2's source and effective_channels_json for r2's link
        let db = try #require(try LibraryAssetDatabase.open(rootURL: s.root, createIfMissing: false, fileManager: .default))
        try db.execute("UPDATE source_context SET conditions_json = ? WHERE source_id = ?;", [.text("{broken"), .text(r2.sourceID)])
        try db.execute("UPDATE sample_asset_links SET effective_channels_json = ? WHERE asset_id = ?;", [.text("{broken"), .text(r2.sourceID)])

        let catalog = try s.service.listMeasurementCatalog(rootURL: s.root)
        #expect(catalog.datasets.contains { $0.datasetID == r1.datasetIDs[0] })
        #expect(catalog.datasets.contains { $0.datasetID == d2 })
        #expect(catalog.decodeIssues.contains { $0.contains("conditions_json") && $0.contains(d2) })
        #expect(catalog.decodeIssues.contains { $0.contains("effective_channels_json") && $0.contains(d2) })
    }
}
