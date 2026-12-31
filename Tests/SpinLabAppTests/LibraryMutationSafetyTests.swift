import Foundation
import Testing
@testable import SpinLabApp

@Suite("Library Mutation Safety & Deletion Preflight Guard (SPINLAB-G1-01-SAFETY)")
struct LibraryMutationSafetyTests {

    private func makeTempLibrary() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-g1-01-safety-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url.appending(path: "batches"), withIntermediateDirectories: true)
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
        let sampleDir = store.sampleDirectoryURL(root, batchID: "DEL_B1", sampleKey: "DEL_S1")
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

    @Test("AC1: A read-only audit has zero file/mtime/content changes and no UID assignment")
    func readOnlyAuditZeroFileChanges() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)

        let sample = LibrarySample(
            id: "AC1_S1",
            displayName: "AC1 Sample 1",
            batchId: "AC1_B1",
            substrateRaw: "STO",
            substrateDisplay: "STO",
            substrateTokens: [],
            substrateTags: [],
            metadata: ["Target": "SRO"],
            orderedMetadata: [LibraryMetadataItem(key: "Target", value: "SRO")],
            numericTags: ["Thickness": 50.0],
            numericDisplay: ["Thickness": "50 nm"],
            sourceSheetName: "Sheet1",
            sourceRowNumber: 1,
            updatedAt: Date(),
            sampleUID: "smp_ac1_fixed_uid"
        )
        let batch = LibraryBatch(
            id: "AC1_B1",
            displayName: "AC1 Batch 1",
            sheetName: "Sheet1",
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: ["AC1_S1"],
            updatedAt: Date()
        )
        try store.createDrawer(for: sample, batch: batch, rootURL: root)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        // Add real measurement and plot files
        let sampleDir = store.sampleDirectoryURL(root, batchID: "AC1_B1", sampleKey: "AC1_S1")
        let measFile = sampleDir.appending(path: "measurements/curve.dat")
        try "meas_data_ac1".write(to: measFile, atomically: true, encoding: .utf8)

        let plotFile = sampleDir.appending(path: "plots/plot.png")
        try "png_data_ac1".write(to: plotFile, atomically: true, encoding: .utf8)

        // Snapshot initial disk state
        let beforeSnapshot = try snapshotDirectoryTree(at: root)

        // Run ChartAssetAuditService.audit
        let auditReport = ChartAssetAuditService.audit(rootURL: root)
        #expect(auditReport.unreadableIndexSampleKeys.isEmpty)

        // Verify that exact filesystem remains 100% byte-for-byte and mtime identical
        let afterSnapshot = try snapshotDirectoryTree(at: root)
        #expect(beforeSnapshot.count == afterSnapshot.count)
        for (path, beforeEntry) in beforeSnapshot {
            guard let afterEntry = afterSnapshot[path] else {
                Issue.record("Missing file after read-only audit: \(path)")
                continue
            }
            #expect(beforeEntry.size == afterEntry.size, "File size changed for \(path)")
            #expect(beforeEntry.data == afterEntry.data, "File content changed for \(path)")
            #expect(beforeEntry.mtime == afterEntry.mtime, "File mtime changed for \(path)")
        }

        // Verify no UID backfill or mutation occurred in sample.json
        let diskSample = store.decodeSample(from: sampleDir.appending(path: "sample.json"))
        #expect(diskSample?.sampleUID == "smp_ac1_fixed_uid")
    }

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
            sampleUID: "smp_ac1_corrupt_uid"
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

        let sampleDir = store.sampleDirectoryURL(root, batchID: "AC1_CORRUPT_B1", sampleKey: "AC1_CORRUPT_S1")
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
        let legacyBatchURL = store.legacyBatchDirectoryURL(root, batchID: "AC1_CORRUPT_B1")
        let preferredBatchURL = store.preferredBatchDirectoryURL(root, batchID: "AC1_CORRUPT_B1")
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

        // --- Test D: Corrupt reference index independently (results_index.json) ---
        let layout = LibraryArtifactLayout(libraryRootURL: root)
        let resultsIndexURL = try layout.resultsIndexURL(sampleKey: "AC1_CORRUPT_S1")
        try FileManager.default.createDirectory(at: resultsIndexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{ corrupt_results_index_syntax_error:".write(to: resultsIndexURL, atomically: true, encoding: .utf8)
        let snapshotRefCorrupt = try snapshotDirectoryTree(at: root)

        let report = ChartAssetAuditService.audit(rootURL: root)
        #expect(report.unreadableIndexSampleKeys.contains("AC1_CORRUPT_S1"))

        let afterRefCorrupt = try snapshotDirectoryTree(at: root)
        #expect(snapshotRefCorrupt == afterRefCorrupt, "Filesystem modified after corrupt reference index audit")
    }

    // MARK: - AC4: Orphan Artifact Collision Blocks Re-creation (S3)

    @Test("AC4: Orphan samples/<sampleKey>/_spinlab artifact blocks re-creation without cleanup or attachment")
    func orphanArtifactBlocksRecreation() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // Create an orphan artifact on disk at samples/smp_0a0a0a01/_spinlab/results_index.json
        // Note: No active sample drawer exists in any batch!
        let layout = LibraryArtifactLayout(libraryRootURL: root)
        let orphanResultsURL = try layout.resultsIndexURL(sampleKey: "smp_0a0a0a01")
        try FileManager.default.createDirectory(at: orphanResultsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let orphanRef = WorkbenchResultReference(
            chartIdentityKey: "orphan_old_chart_key",
            chartImagePath: "samples/smp_0a0a0a01/charts/old_chart.png",
            manifestPath: "samples/smp_0a0a0a01/charts/old_chart.manifest.json",
            workflowID: "AHE",
            generatedAt: Date()
        )
        let orphanResults = WorkbenchResultsIndex(sampleKey: "smp_0a0a0a01", updatedAt: Date(), references: [orphanRef])
        try LibraryChartIndexStore(layout: layout).encodeResultsIndex(orphanResults).write(to: orphanResultsURL)
        let initialOrphanBytes = try Data(contentsOf: orphanResultsURL)

        // 1. NativeSampleCreationService.createSample must be blocked
        let draft = CreateNativeSampleDraft(
            batchId: "ORPHAN",
            substrateDescription: "STO",
            displayName: "New Sample Same Locator",
            sampleUID: "smp_0a0a0a01"
        )
        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .failure(error) = outcome else {
            Issue.record("Expected failure on orphan artifact collision, got \(outcome)")
            return
        }
        guard case let .orphanArtifactCollision(msg) = error else {
            Issue.record("Expected .orphanArtifactCollision error, got \(error)")
            return
        }
        #expect(msg.contains("smp_0a0a0a01"))

        // Assert: NO sample drawer created, orphan artifact untouched
        let expectedSampleDir = store.sampleDirectoryURL(root, batchID: "ORPHAN", sampleKey: "smp_0a0a0a01")
        #expect(!FileManager.default.fileExists(atPath: expectedSampleDir.path))
        #expect(try Data(contentsOf: orphanResultsURL) == initialOrphanBytes)

        // 2. LibraryStore.createDrawer must also be blocked
        let sampleObj = LibrarySample(
            id: "smp_0a0a0a01",
            displayName: "New Sample",
            batchId: "ORPHAN",
            substrateRaw: "STO",
            substrateDisplay: "STO",
            substrateTokens: [],
            substrateTags: [],
            metadata: [:],
            orderedMetadata: [],
            numericTags: [:],
            numericDisplay: [:],
            sourceSheetName: nil,
            sourceRowNumber: nil,
            updatedAt: Date()
        )
        let batchObj = LibraryBatch(id: "ORPHAN", displayName: "ORPHAN", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["smp_0a0a0a01"], updatedAt: Date())
        #expect(throws: LibraryMutationSafetyError.self) {
            try store.createDrawer(for: sampleObj, batch: batchObj, rootURL: root)
        }
        #expect(!FileManager.default.fileExists(atPath: expectedSampleDir.path))
        #expect(try Data(contentsOf: orphanResultsURL) == initialOrphanBytes)
    }

    // MARK: - AC6: Regression & Compatibility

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

    @Test("F004: Stale library_index does not mask orphan artifact collision during native creation")
    func staleIndexDoesNotMaskOrphanArtifactDuringCreation() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)

        let targetSampleId = "smp_0a0a0a02"

        // 1. Create a library index that still records smp_0a0a0a02
        let staleIndex = LibraryIndex(
            createdAt: Date(),
            updatedAt: Date(),
            registryInternalPath: nil,
            registrySourcePath: nil,
            batches: [
                LibraryBatch(
                    id: "B_NEW",
                    displayName: "B New",
                    sheetName: "",
                    metadata: [:],
                    numericTags: [:],
                    numericDisplay: [:],
                    sampleKeys: [targetSampleId],
                    updatedAt: Date()
                )
            ],
            samples: [
                LibrarySample(
                    id: targetSampleId,
                    displayName: "S Orphan",
                    batchId: "B_NEW",
                    substrateRaw: "STO",
                    substrateDisplay: "STO",
                    substrateTokens: [],
                    substrateTags: [],
                    metadata: [:],
                    orderedMetadata: [],
                    numericTags: [:],
                    numericDisplay: [:],
                    sourceSheetName: nil,
                    sourceRowNumber: nil,
                    updatedAt: Date()
                )
            ]
        )
        _ = store.saveIndex(staleIndex, to: root)

        // Notice: Physical sample drawer for smp_0a0a0a02 does NOT exist on disk!
        // But orphan artifact exists in samples/smp_0a0a0a02/_spinlab/
        let layout = LibraryArtifactLayout(libraryRootURL: root)
        let spinlabDir = root.appending(path: "samples/\(targetSampleId)/_spinlab", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: spinlabDir, withIntermediateDirectories: true)
        let resultsURL = try layout.resultsIndexURL(sampleKey: targetSampleId)
        let dummyIndex = WorkbenchResultsIndex(
            sampleKey: targetSampleId,
            updatedAt: Date(),
            references: [
                WorkbenchResultReference(
                    chartIdentityKey: "orphan-chart-id",
                    chartImagePath: "samples/\(targetSampleId)/charts/c1.png",
                    manifestPath: "samples/\(targetSampleId)/charts/c1.manifest.json",
                    workflowID: "transport",
                    generatedAt: Date()
                )
            ]
        )
        try JSONEncoder().encode(dummyIndex).write(to: resultsURL)

        // Verify detectOrphanArtifact directly detects the orphan despite stale index:
        let (isOrphan, orphanPath) = LibraryMutationSafetyGuard.detectOrphanArtifact(
            sampleKey: targetSampleId,
            rootURL: root,
            fileManager: store.fileManager
        )
        #expect(isOrphan == true, "Stale index must not mask orphan artifact")
        #expect(orphanPath?.contains(targetSampleId) == true)

        // 2. User attempts to create new sample with locator 'S_ORPHAN' in B_NEW
        let draft = CreateNativeSampleDraft(
            batchId: "B_NEW",
            substrateDescription: "STO",
            displayName: "New S Orphan",
            sampleUID: "smp_0a0a0a02"
        )

        let creationService = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let result = creationService.createSample(draft: draft, rootURL: root, libraryStore: store, settings: .default)
        guard case let .failure(error) = result else {
            Issue.record("createSample must fail when orphan artifact exists, even if stale index lists the sampleKey")
            return
        }
        guard case let .orphanArtifactCollision(msg) = error else {
            Issue.record("Expected .orphanArtifactCollision error, got \(error)")
            return
        }
        #expect(msg.contains(targetSampleId))

        // Verify the orphan artifact was not touched or attached
        let resultsData = try Data(contentsOf: resultsURL)
        let reloaded = try JSONDecoder().decode(WorkbenchResultsIndex.self, from: resultsData)
        #expect(reloaded.references.first?.chartIdentityKey == "orphan-chart-id")
    }

    // MARK: - R02: Unreadable Orphan Directory Fails Closed

    @Test("R02: Unreadable orphan Workbench directory fails closed during native sample creation",
          .disabled(if: geteuid() == 0, "root ignores POSIX permission bits, so the directory cannot be made unreadable"))
    func unreadableOrphanWorkbenchDirectoryFailsClosedDuringCreation() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let creationService = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let targetKey = "smp_0a0a0a03"

        // Create orphan Workbench _spinlab directory without an active sample drawer
        let spinlabDir = root.appending(path: "samples/\(targetKey)/_spinlab", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: spinlabDir, withIntermediateDirectories: true)
        let dummyFile = spinlabDir.appending(path: "results_index.json")
        try "{}".write(to: dummyFile, atomically: true, encoding: .utf8)

        // Make spinlab directory unreadable (permission 0o000)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: spinlabDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: spinlabDir.path)
        }

        // 1. detectOrphanArtifact must return true fail-closed
        let (isOrphan, orphanPath) = LibraryMutationSafetyGuard.detectOrphanArtifact(sampleKey: targetKey, rootURL: root)
        #expect(isOrphan, "detectOrphanArtifact must fail-closed on unreadable directory")
        #expect(orphanPath != nil)

        // 2. Attempting to create native sample with this locator must fail-closed
        let draft = CreateNativeSampleDraft(
            batchId: "R02_B1",
            substrateDescription: "STO",
            displayName: "Test R02",
            sampleUID: "smp_0a0a0a03"
        )
        let outcome = creationService.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        switch outcome {
        case .failure(let err):
            switch err {
            case .orphanArtifactCollision(let msg):
                #expect(msg.contains("smp_0a0a0a03") || msg.contains("samples/"))
            default:
                #expect(err.localizedDescription.contains("Orphan artifact") || err.localizedDescription.contains("smp_0a0a0a03"))
            }
        default:
            Issue.record("Expected .failure but got \(outcome)")
        }

        // Verify zero drawers created under batches/
        let sampleDir = store.sampleDirectoryURL(root, batchID: "R02_B1", sampleKey: targetKey)
        #expect(!FileManager.default.fileExists(atPath: sampleDir.path), "Sample drawer must not be created")
    }

    // MARK: - Fixtures

    private func makeRegistrySample(
        id: String, batch: String, metadata: [String: String], numericTags: [String: Double] = [:]
    ) -> LibrarySample {
        LibrarySample(
            id: id, displayName: id, batchId: batch, substrateRaw: "STO", substrateDisplay: "STO",
            substrateTokens: [], substrateTags: [], metadata: metadata,
            orderedMetadata: metadata.keys.sorted().map { LibraryMetadataItem(key: $0, value: metadata[$0] ?? "") },
            numericTags: numericTags, numericDisplay: [:],
            sourceSheetName: "Sheet1", sourceRowNumber: 1, updatedAt: Date()
        )
    }

    private func makeRegistryBatch(id: String, keys: [String]) -> LibraryBatch {
        LibraryBatch(id: id, displayName: id, sheetName: "Sheet1", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: keys, updatedAt: Date())
    }
}
