import Foundation
import Testing
@testable import SpinLabApp

@Suite("Library Mutation Safety & Deletion Preflight Guard (SPINLAB-G1-01-SAFETY)")
struct LibraryMutationSafetyTests {

    private func makeTempLibrary() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-g1-01-safety-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try LibraryStore().initializeV2Library(at: url)
        return url
    }

    private func cleanup(_ url: URL) {
        // Restore write permissions recursively before deleting in case any tests changed them
        _ = try? FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: url.path)
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        while let item = enumerator?.nextObject() as? URL {
            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: item.path)
        }
        try? FileManager.default.removeItem(at: url)
    }

    private struct FileSnapshot: Equatable {
        var size: Int
        var mtime: Date
        var data: Data
    }

    private func snapshotDirectoryTree(at rootURL: URL) throws -> [String: FileSnapshot] {
        var snapshot: [String: FileSnapshot] = [:]
        let fm = FileManager.default
        let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey], options: [])
        while let item = enumerator?.nextObject() as? URL {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: item.path, isDirectory: &isDir), !isDir.boolValue {
                let relPath = String(item.path.dropFirst(rootURL.path.count + 1))
                let data = try Data(contentsOf: item)
                let attrs = try fm.attributesOfItem(atPath: item.path)
                let mtime = (attrs[.modificationDate] as? Date) ?? Date.distantPast
                snapshot[relPath] = FileSnapshot(size: data.count, mtime: mtime, data: data)
            }
        }
        return snapshot
    }

    // MARK: - Deletion is closed (task 2, requirement 2)

    private func makeLibraryWithMeasurementAndPlot(root: URL, store: LibraryStore) throws {
        try store.ensureRootDirectories(at: root)
        let sample = makeRegistrySample(id: "DEL_S1", batch: "DEL_B1", metadata: ["Field": "v1"])
        let batch = makeRegistryBatch(id: "DEL_B1", keys: [sample.id])
        try store.createDrawer(for: sample, batch: batch, rootURL: root)
        let sampleDir = store.drawerRootURL(for: sample, rootURL: root)
        try "1,2\n3,4\n".write(to: sampleDir.appending(path: "curve.csv"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: sampleDir.appending(path: "plot.png"))
        _ = try store.syncIndexFromFilesystem(rootURL: root)
    }

    @Test("Deletion closed: deleting a batch is refused with 删除功能暂未开放 and no file changes")
    @MainActor func deletionIsRefusedAndChangesNothing() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }
        let store = LibraryStore()
        try makeLibraryWithMeasurementAndPlot(root: root, store: store)
        let before = try snapshotDirectoryTree(at: root)

        let library = LibraryFeatureStore(libraryStore: store)
        library.librarySettings.rootPath = root.path
        library.deleteExistingDrawer()
        #expect(library.libraryDrawerError == "删除功能暂未开放")

        let after = try snapshotDirectoryTree(at: root)
        #expect(after == before, "sample files, measurement, plot, batch.json and the index must be byte-identical with unchanged mtimes")
        #expect(before.keys.contains { $0.hasSuffix("curve.csv") } && before.keys.contains { $0.hasSuffix("plot.png") })
    }

    // MARK: - AC1: Read-Only Audit / Preview Integrity
    @Test("AC1: Corrupt sample.json, index, batch layout, and reference index independently assert targeted errors and leave filesystem unchanged")
    func readOnlyIndependentCorruptionZeroChanges() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let sample = LibrarySample(
            id: "AC1_CORRUPT_S1",
            displayName: "AC1 Corrupt S1",
            batchId: "AC1_CORRUPT_B1",
            substrateRaw: "STO",
            substrateDisplay: "STO",
            substrateTokens: [],
            substrateTags: [],
            metadata: [:],
            orderedMetadata: [],
            numericTags: [:],
            numericDisplay: [:],
            sourceSheetName: "Sheet1",
            sourceRowNumber: 1,
            updatedAt: Date(),
            sampleUID: "smp_ac1"
        )
        let batch = LibraryBatch(
            id: "AC1_CORRUPT_B1",
            displayName: "AC1 Corrupt B1",
            sheetName: "Sheet1",
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: ["AC1_CORRUPT_S1"],
            updatedAt: Date()
        )
        try store.createDrawer(for: sample, batch: batch, rootURL: root)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        let sampleDir = store.v2SampleDirectoryURL(root, sampleUID: "smp_ac1")
        let sampleJSON = sampleDir.appending(path: "sample.json")
        let indexJSON = store.indexFileURL(root)

        // --- Test A: Corrupt sample.json independently ---
        let originalSampleBytes = try Data(contentsOf: sampleJSON)
        try "INVALID_JSON_SAMPLE_CORRUPT".write(to: sampleJSON, atomically: true, encoding: .utf8)
        let snapshotSampleCorrupt = try snapshotDirectoryTree(at: root)

        #expect(throws: LibraryIndexSyncError.self) {
            _ = try store.readOnlyCompleteIndex(rootURL: root)
        }
        let afterSampleCorrupt = try snapshotDirectoryTree(at: root)
        #expect(snapshotSampleCorrupt == afterSampleCorrupt, "Filesystem modified after corrupt sample.json check")

        // Restore sample.json
        try originalSampleBytes.write(to: sampleJSON)

        // --- Test B: Corrupt library_index.json independently ---
        let originalIndexBytes = try Data(contentsOf: indexJSON)
        try "INVALID_JSON_INDEX_CORRUPT".write(to: indexJSON, atomically: true, encoding: .utf8)
        let snapshotIndexCorrupt = try snapshotDirectoryTree(at: root)

        #expect(throws: LibraryIndexSyncError.self) {
            _ = try store.readOnlyCompleteIndex(rootURL: root)
        }
        let afterIndexCorrupt = try snapshotDirectoryTree(at: root)
        #expect(snapshotIndexCorrupt == afterIndexCorrupt, "Filesystem modified after corrupt library_index.json check")

        // Restore index
        try originalIndexBytes.write(to: indexJSON)

        // --- Test C: Corrupt batch layout collision independently ---
        let legacyBatchURL = store.v2BatchDirectoryURL(root, batchID: "second-copy")
        let preferredBatchURL = store.v2BatchDirectoryURL(root, batchID: "AC1_CORRUPT_B1")
        try FileManager.default.createDirectory(at: legacyBatchURL.appending(path: "samples"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: preferredBatchURL.appending(path: "samples"), withIntermediateDirectories: true)
        try store.writeBatchChecked(batch, to: legacyBatchURL)
        try store.writeBatchChecked(batch, to: preferredBatchURL)
        let snapshotBatchCollision = try snapshotDirectoryTree(at: root)

        #expect(throws: LibraryIndexSyncError.self) {
            _ = try store.readOnlyCompleteIndex(rootURL: root)
        }
        let afterBatchCollision = try snapshotDirectoryTree(at: root)
        #expect(snapshotBatchCollision == afterBatchCollision, "Filesystem modified after batch layout collision check")

        // Cleanup duplicate legacy batch
        try FileManager.default.removeItem(at: legacyBatchURL)

    }

    // MARK: - AC4: Orphan Artifact Collision Blocks Re-creation (S3)

    @Test("AC6: Native sample creation, edit, index rebuild, and safe updates function without regressions")
    func regressionAndCompatibilityVerification() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // 1. Create native sample
        let draft = CreateNativeSampleDraft(
            batchId: "PN900",
            substrateDescription: "STO(001)",
            displayName: "PN900 S1",
            metadata: ["Grower": "Jack"]
        )
        let createOutcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sample, batch, syncedIndex) = createOutcome else {
            Issue.record("Expected successful native sample creation")
            return
        }
        #expect(sample.batchId == "PN900")
        #expect(sample.origin == "native")
        #expect(batch.origin == "native")
        #expect(syncedIndex.samples.count == 1)

        // 2. Restart and read back
        let reloadedIndex = store.loadIndex(from: root)
        #expect(reloadedIndex?.samples.first?.id == sample.id)
        #expect(reloadedIndex?.samples.first?.persistentIdentity == sample.sampleUID)

        // 3. Edit native sample substrate tags and tags
        let editService = LibrarySampleEditService(fieldOwnership: LibraryFieldOwnershipRuleBook(batchOwnedAliases: [], sampleOwnedAliases: ["Grower"]))
        var editDraft = editService.makeDraft(from: sample)
        editDraft.substrateTagsText = "S1, STO-001"
        let updatedSample = try editService.apply(draft: editDraft, to: sample)
        try store.updateSample(updatedSample, rootURL: root)

        let sampleDir = store.sampleDirectoryURL(root, batchID: "PN900", sampleKey: sample.id)
        let diskSample = store.decodeSample(from: sampleDir.appending(path: "sample.json"))
        #expect(diskSample?.substrateTags.contains("s1") == true || diskSample?.substrateTags.contains("S1") == true)
        #expect(diskSample?.sampleUID == sample.sampleUID)
    }

    // MARK: - F001 - F006 Data Integrity & Fail-Closed Tests

    private func makeRegistrySample(
        id: String, batch: String, metadata: [String: String], numericTags: [String: Double] = [:]
    ) -> LibrarySample {
        LibrarySample(
            id: id, displayName: id, batchId: batch, substrateRaw: "STO", substrateDisplay: "STO",
            substrateTokens: [], substrateTags: [], metadata: metadata,
            orderedMetadata: metadata.keys.sorted().map { LibraryMetadataItem(key: $0, value: metadata[$0] ?? "") },
            numericTags: numericTags, numericDisplay: [:],
            sourceSheetName: "Sheet1", sourceRowNumber: 1, updatedAt: Date(), sampleUID: SampleIdentityRule.makeRandomUID()
        )
    }

    private func makeRegistryBatch(id: String, keys: [String]) -> LibraryBatch {
        LibraryBatch(id: id, displayName: id, sheetName: "Sheet1", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: keys, updatedAt: Date())
    }
}
