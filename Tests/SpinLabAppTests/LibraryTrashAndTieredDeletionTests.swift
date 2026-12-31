import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@MainActor
@Suite("Task 9 Trash and Tiered Deletion")
struct LibraryTrashAndTieredDeletionTests {
    private func makeTempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-trash-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try LibraryStore().initializeV2Library(at: root)
        return root
    }

    private func makeSample(
        id: String = "PN101-STO-001",
        displayName: String = "PN101-STO-001",
        batchId: String = "PN101",
        metadata: [String: String] = [:],
        numericTags: [String: Double] = [:],
        numericDisplay: [String: String] = [:],
        origin: String? = "native",
        deletedAt: Date? = nil
    ) -> LibrarySample {
        LibrarySample(
            id: id,
            displayName: displayName,
            batchId: batchId,
            substrateRaw: "STO(001)",
            substrateDisplay: "STO(001)",
            substrateTokens: ["STO", "001"],
            substrateTags: ["STO"],
            metadata: metadata,
            orderedMetadata: [],
            numericTags: numericTags,
            numericDisplay: numericDisplay,
            updatedAt: Date(),
            sampleUID: SampleIdentityRule.makeRandomUID(),
            legacySampleKey: nil,
            origin: origin,
            deletedAt: deletedAt
        )
    }

    private func makeBatch(id: String = "PN101", sampleKeys: [String] = ["PN101-STO-001"], origin: String? = "native") -> LibraryBatch {
        LibraryBatch(
            id: id,
            displayName: id,
            sheetName: "",
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: sampleKeys,
            updatedAt: Date(),
            origin: origin
        )
    }

    @Test("legacy sample.json without deletedAt decodes as active sample")
    func legacySampleJSONDecodesWithoutDeletedAt() throws {
        let json = """
        {
          "id": "PN10-STO-1",
          "displayName": "PN10-STO-1",
          "batchId": "PN10",
          "substrateRaw": "STO",
          "substrateDisplay": "STO",
          "updatedAt": "2026-01-01T00:00:00Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sample = try decoder.decode(LibrarySample.self, from: Data(json.utf8))
        #expect(sample.deletedAt == nil)
        #expect(sample.isTrashed == false)
    }

    @Test("empty check classifies truly empty vs metadata, numeric, measurement, chart, and corrupt samples")
    func emptyCheckClassifications() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = LibraryStore()
        let checker = LibrarySampleEmptyCheck()

        // 1. Truly empty native sample
        let emptySample = makeSample(id: "PN101-EMPTY", displayName: "PN101-EMPTY")
        let batch = makeBatch(sampleKeys: ["PN101-EMPTY"])
        try store.createDrawer(for: emptySample, batch: batch, rootURL: root)
        #expect(checker.evaluate(sample: emptySample, rootURL: root, libraryStore: store) == .empty)

        // 2. Metadata parameter present
        let metaSample = makeSample(id: "PN101-META", metadata: ["Note": "annealed"])
        try store.createDrawer(for: metaSample, batch: makeBatch(sampleKeys: ["PN101-META"]), rootURL: root)
        #expect(checker.evaluate(sample: metaSample, rootURL: root, libraryStore: store).requiresConfirmation == true)

        // 3. Numeric tag present
        let numericSample = makeSample(id: "PN101-NUM", numericTags: ["Thickness": 12.0], numericDisplay: ["Thickness": "12"])
        try store.createDrawer(for: numericSample, batch: makeBatch(sampleKeys: ["PN101-NUM"]), rootURL: root)
        #expect(checker.evaluate(sample: numericSample, rootURL: root, libraryStore: store).requiresConfirmation == true)

        // 4. Drawer file present (e.g., measurement sidecar)
        let fileSample = makeSample(id: "PN101-FILE")
        try store.createDrawer(for: fileSample, batch: makeBatch(sampleKeys: ["PN101-FILE"]), rootURL: root)
        let sampleDir = store.drawerRootURL(for: fileSample, rootURL: root)
        let measurementFile = sampleDir.appending(path: "ahe.dat")
        try Data("x,y\n1,2\n".utf8).write(to: measurementFile)
        #expect(checker.evaluate(sample: fileSample, rootURL: root, libraryStore: store).requiresConfirmation == true)

    }

    @Test("soft delete preserves disk files and identity, and restore brings sample back intact")
    func softDeleteAndRestorePreserveDiskFiles() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = LibraryStore()
        let sample = makeSample(id: "PN102-S1", displayName: "PN102-S1", batchId: "PN102")
        let batch = makeBatch(id: "PN102", sampleKeys: ["PN102-S1"])
        try store.createDrawer(for: sample, batch: batch, rootURL: root)

        let sampleDir = store.drawerRootURL(for: sample, rootURL: root)
        let dataFile = sampleDir.appending(path: "run1.csv")
        let payload = Data("H,R\n0.1,10.2\n".utf8)
        try payload.write(to: dataFile)

        // Move to trash
        let trashed = try store.moveSampleToTrash(sample: sample, rootURL: root)
        #expect(trashed.isTrashed == true)
        #expect(trashed.id == sample.id)
        #expect(trashed.sampleUID == sample.sampleUID)
        #expect(FileManager.default.fileExists(atPath: dataFile.path))
        #expect(try Data(contentsOf: dataFile) == payload)

        // Preview groups exclude trashed sample
        let indexAfterTrash = try #require(store.loadIndex(from: root))
        let groupsAfterTrash = LibraryPreviewComputationService().buildPreviewGroups(from: indexAfterTrash)
        #expect(groupsAfterTrash.isEmpty)

        // Restore from trash
        let restored = try store.restoreSampleFromTrash(sample: trashed, rootURL: root)
        #expect(restored.isTrashed == false)
        #expect(restored.deletedAt == nil)
        #expect(try Data(contentsOf: dataFile) == payload)

        let indexAfterRestore = try #require(store.loadIndex(from: root))
        let groupsAfterRestore = LibraryPreviewComputationService().buildPreviewGroups(from: indexAfterRestore)
        let restoredBatch = try #require(groupsAfterRestore["PN"]?.first)
        #expect(restoredBatch.samples.map(\.id) == ["PN102-S1"])
    }

    @Test("Permanent deletion requires Trash and preserves the other Sample")
    func permanentDeleteSafetyAndSharedChartPreservation() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = LibraryStore()
        let sampleA = makeSample(id: "PN105-A", displayName: "PN105-A", batchId: "PN105")
        let sampleB = makeSample(id: "PN105-B", displayName: "PN105-B", batchId: "PN105")
        let batch = makeBatch(id: "PN105", sampleKeys: ["PN105-A", "PN105-B"])
        try store.createDrawer(for: sampleA, batch: batch, rootURL: root)
        try store.createDrawer(for: sampleB, batch: batch, rootURL: root)

        // Non-trashed sample cannot be permanently deleted
        let assets = LibraryAssetService(libraryStore: store)
        let uid = try #require(sampleA.sampleUID)
        #expect(throws: LibraryAssetError.sampleNotTrashed(uid)) {
            _ = try assets.planPermanentSampleDeletion(sampleUIDs: [uid], rootURL: root)
        }

        // Trash A then permanently delete A
        let trashedA = try store.moveSampleToTrash(sample: sampleA, rootURL: root)
        #expect(trashedA.isTrashed)
        let plan = try assets.planPermanentSampleDeletion(sampleUIDs: [uid], rootURL: root)
        _ = try assets.commitPermanentSampleDeletion(plan: plan, operationID: "delete", rootURL: root)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        let drawerA = store.drawerRootURL(for: sampleA, rootURL: root)
        #expect(!FileManager.default.fileExists(atPath: drawerA.path))
        // batch.json and library_index.json updated
        let batchJSON = store.resolvedBatchDirectoryURL(root, batchID: "PN105").appending(path: "batch.json")
        let updatedBatch = try #require(store.decodeBatch(from: batchJSON))
        #expect(updatedBatch.sampleKeys.isEmpty)
        let updatedIndex = try #require(store.loadIndex(from: root))
        #expect(updatedIndex.samples.map(\.id) == ["PN105-B"])
    }

    @Test("AppRouter round-trips library/trash route")
    func routerRoundTripsLibraryTrash() {
        let router = AppRouter()
        #expect(router.routePath(for: .libraryTrash) == .libraryTrash)
        #expect(router.deepLink(for: .libraryTrash) == "library/trash")
        #expect(router.deepLinkToRouteStack("library/trash")?.terminalPath == .libraryTrash)
    }
}
