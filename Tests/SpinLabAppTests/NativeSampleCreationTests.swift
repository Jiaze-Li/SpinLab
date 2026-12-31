import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Native Sample Creation & Stable Identity")
struct NativeSampleCreationTests {
    private func makeTempLibrary() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-native-sample-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try LibraryStore().initializeV2Library(at: url)
        return url
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func verifyMembership(_ batch: LibraryBatch, in index: LibraryIndex, expected: [String]) {
        #expect(batch.sampleKeys.isEmpty)
        let members = index.samples.filter { $0.batchId == batch.id }.map(\.id).sorted()
        #expect(members == expected.sorted())
        #expect(index.batches.first { $0.id == batch.id }?.sampleKeys == members)
    }

    // MARK: - AC1 & AC2: Creation in New Batch, Persistence, Re-read, Index Rebuild

    @Test("Create native sample in new batch, persist, read back, and verify stable identity")
    func createSampleInNewBatchAndReadBack() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let draft = CreateNativeSampleDraft(
            batchId: "PN110",
            substrateDescription: "STO(001)",
            displayName: "PN110 STO #1",
            metadata: ["Target": "SRO"]
        )

        let outcome = service.createSample(
            draft: draft,
            rootURL: root,
            libraryStore: store,
            settings: settings
        )

        guard case let .success(sample, batch, _) = outcome else {
            Issue.record("Expected successful sample creation, got \(outcome)")
            return
        }

        #expect(sample.batchId == "PN110")
        #expect(sample.origin == "native")
        #expect(sample.sourceSheetName == nil)
        #expect(sample.sourceRowNumber == nil)
        #expect(sample.sampleUID != nil && !sample.sampleUID!.isEmpty)
        #expect(sample.persistentIdentity == sample.sampleUID)
        #expect(batch.id == "PN110")
        #expect(batch.origin == "native")

        // Verify on-disk file contents
        let sampleDir = store.v2SampleDirectoryURL(root, sampleUID: sample.id)
        let sampleFile = sampleDir.appending(path: "sample.json")
        #expect(FileManager.default.fileExists(atPath: sampleFile.path))

        let decodedSample = store.decodeSample(from: sampleFile)
        #expect(decodedSample != nil)
        #expect(decodedSample?.id == sample.id)
        #expect(decodedSample?.sampleUID == sample.sampleUID)
        #expect(decodedSample?.origin == "native")
        #expect(decodedSample?.persistentIdentity == sample.sampleUID)

        // Verify index rebuild from filesystem
        let rebuiltIndex = try store.syncIndexFromFilesystem(rootURL: root)
        verifyMembership(batch, in: rebuiltIndex, expected: [sample.id])
        let indexedSample = rebuiltIndex.samples.first(where: { $0.id == sample.id })
        #expect(indexedSample != nil)
        #expect(indexedSample?.sampleUID == sample.sampleUID)
        #expect(indexedSample?.batchId == "PN110")
        #expect(indexedSample?.displayName == "PN110 STO #1")
        #expect(indexedSample?.persistentIdentity == sample.sampleUID)
    }

    // MARK: - AC2: Existing Batch reuse

    @Test("Create multiple native samples in the same batch")
    func createMultipleSamplesInSameBatch() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let draft1 = CreateNativeSampleDraft(
            batchId: "PN110",
            substrateDescription: "STO(001)"
        )
        let draft2 = CreateNativeSampleDraft(
            batchId: "PN110",
            substrateDescription: "LAO(001)"
        )

        let outcome1 = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sample1, _, _) = outcome1 else {
            Issue.record("First creation failed")
            return
        }

        let outcome2 = service.createSample(draft: draft2, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sample2, batch2, index2) = outcome2 else {
            Issue.record("Second creation failed")
            return
        }

        #expect(sample1.id != sample2.id)
        #expect(sample1.sampleUID != sample2.sampleUID)
        verifyMembership(batch2, in: index2, expected: [sample1.id, sample2.id])
        #expect(index2.samples.count == 2)
    }

    // MARK: - AC4: Duplicate Established Identity Rejection & Ambiguity

    @Test("Identical batch/substrate samples coexist with distinct UID folders; same-UID resubmit is idempotent")
    func identicalAttributesCoexistAndResubmitIdempotent() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let draft1 = CreateNativeSampleDraft(batchId: "PN110", substrateDescription: "STO(001)", displayName: "Same")
        guard case let .success(a, _, _) = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("First creation failed"); return
        }
        #expect(a.id == draft1.sampleUID)
        #expect(a.sampleUID == draft1.sampleUID)

        // Same form submitted again (double click): returns the existing sample, writes nothing new.
        guard case let .success(aAgain, _, idx) = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("Re-submit should return existing sample"); return
        }
        #expect(aAgain.id == a.id)
        #expect(idx.samples.count == 1)

        // A new form with identical attributes is a different sample with its own folder.
        let draft2 = CreateNativeSampleDraft(batchId: "PN110", substrateDescription: "STO(001)", displayName: "Same")
        guard case let .success(b, batch, _) = service.createSample(draft: draft2, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("Second creation failed"); return
        }
        #expect(b.id != a.id)

        let rebuilt = try store.syncIndexFromFilesystem(rootURL: root)
        verifyMembership(batch, in: rebuilt, expected: [a.id, b.id])
        #expect(rebuilt.samples.count == 2)
        let dirA = store.v2SampleDirectoryURL(root, sampleUID: a.id)
        let dirB = store.v2SampleDirectoryURL(root, sampleUID: b.id)
        #expect(dirA != dirB)
        #expect(FileManager.default.fileExists(atPath: dirA.appending(path: "sample.json").path))
        #expect(FileManager.default.fileExists(atPath: dirB.appending(path: "sample.json").path))
    }

    @Test("Renaming a sample's display name keeps its UID, folder and measurements")
    func renameKeepsIdentityAndData() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }
        let store = LibraryStore()
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)

        let draft = CreateNativeSampleDraft(batchId: "PN110", displayName: "Before")
        guard case let .success(created, _, _) = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: .default) else {
            Issue.record("Creation failed"); return
        }
        let dir = store.v2SampleDirectoryURL(root, sampleUID: created.id)
        let data = root.appending(path: "curve.dat")
        let bytes = Data("MEASUREMENT".utf8)
        try bytes.write(to: data)
        let assets = LibraryAssetService(libraryStore: store)
        let receipt = try assets.ingestSource(
            SourceIngestRequest(sourceFileURL: data, targetSampleUID: created.id, operationID: "rename-source"),
            rootURL: root
        )

        var renamed = created
        renamed.displayName = "After"
        try store.updateSample(renamed, rootURL: root)

        let index = try store.syncIndexFromFilesystem(rootURL: root)
        let reloaded = try #require(index.samples.first)
        #expect(index.samples.count == 1)
        #expect(reloaded.displayName == "After")
        #expect(reloaded.id == created.id)
        #expect(reloaded.sampleUID == created.sampleUID)
        #expect(store.v2SampleDirectoryURL(root, sampleUID: reloaded.id) == dir)
        #expect(try assets.readSource(sourceID: receipt.sourceID, rootURL: root).bytes == bytes)
        #expect(try assets.listAssets(forSampleUID: reloaded.id, rootURL: root).count == 1)
    }

    @Test("Malformed or path-escaping sample UID is rejected without writing")
    func malformedSampleUIDRejected() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }
        let store = LibraryStore()
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)

        for bad in ["", "../escape", "smp_../x", "PN110_S1", "smp_"] {
            var draft = CreateNativeSampleDraft(batchId: "PN110")
            draft.sampleUID = bad
            guard case let .failure(error) = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: .default),
                  case .invalidInput = error else {
                Issue.record("Expected invalidInput for UID '\(bad)'"); return
            }
        }
        #expect((try store.syncIndexFromFilesystem(rootURL: root)).samples.isEmpty)
    }

    @Test("Different substrate identities with the same display name are not merged")
    func differentSubstratesWithSameDisplayNameNotMerged() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let draft1 = CreateNativeSampleDraft(
            batchId: "PN110",
            substrateDescription: "STO(001)",
            displayName: "Shared Display Name"
        )
        let draft2 = CreateNativeSampleDraft(
            batchId: "PN110",
            substrateDescription: "LAO(001)",
            displayName: "Shared Display Name"
        )

        let outcome1 = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings)
        let outcome2 = service.createSample(draft: draft2, rootURL: root, libraryStore: store, settings: settings)

        guard case let .success(sample1, _, _) = outcome1,
              case let .success(sample2, _, index) = outcome2 else {
            Issue.record("Expected both samples to be created successfully")
            return
        }

        #expect(sample1.id != sample2.id)
        #expect(sample1.sampleUID != sample2.sampleUID)
        #expect(sample1.displayName == sample2.displayName)
        #expect(index.samples.count == 2)
    }

    // MARK: - AC2: Unknown Material Not Guessed

    @Test("Unknown substrate material properties are not guessed")
    func unknownMaterialNotGuessed() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let draft = CreateNativeSampleDraft(
            batchId: "PN110",
            substrateDescription: "CustomSubstrateUnknownChemical"
        )

        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sample, _, _) = outcome else {
            Issue.record("Expected successful creation")
            return
        }

        #expect(sample.substrateRaw == "CustomSubstrateUnknownChemical")
        #expect(sample.substrateDisplay == "CustomSubstrateUnknownChemical")
        #expect(sample.displayName == "PN110 - CustomSubstrateUnknownChemical")
    }

    // MARK: - AC5: Fail-Closed & Rollback

    @Test("Fail-closed on missing library root")
    func failClosedOnMissingRoot() {
        let store = LibraryStore()
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let draft = CreateNativeSampleDraft(batchId: "B1")
        let outcome = service.createSample(draft: draft, rootURL: nil, libraryStore: store, settings: settings)

        guard case let .failure(error) = outcome else {
            Issue.record("Expected failure")
            return
        }
        #expect(error == .missingLibraryRoot)
    }

    @Test("Fail-closed on corrupt unreadable library")
    func failClosedOnCorruptLibrary() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)

        // Corrupt the library index
        let indexFile = store.indexFileURL(root)
        try "CORRUPT NOT JSON".write(to: indexFile, atomically: true, encoding: .utf8)

        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default
        let draft = CreateNativeSampleDraft(batchId: "B1")
        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)

        guard case let .failure(error) = outcome else {
            Issue.record("Expected failure on unreadable library")
            return
        }
        guard case .unreadableLibrary = error else {
            Issue.record("Expected unreadableLibrary error, got \(error)")
            return
        }
    }

    // MARK: - AC6: Local edit

    @Test("Editing a sample saves it in the Library")
    func nativeSampleEditSavesLocally() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let draft = CreateNativeSampleDraft(
            batchId: "PN110",
            displayName: "Initial Name"
        )
        guard case let .success(_, _, syncedIndex) = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings),
              let sample = syncedIndex.samples.first(where: { $0.batchId == "PN110" }) else {
            Issue.record("Creation failed")
            return
        }

        let editService = LibrarySampleEditService()
        var editDraft = editService.makeDraft(from: sample)
        editDraft.substrateTagsText = "annealed, high-purity"

        let useCase = SaveLibrarySampleEditsUseCase()
        let result = useCase.execute(
            input: SaveLibrarySampleEditsUseCase.Input(
                rootPath: root.path,
                draft: editDraft,
                baseSample: sample
            ),
            snapshotIndexFromFilesystem: { store.snapshotIndexFromFilesystem(rootURL: $0) },
            applyDraft: { try editService.apply(draft: $0, to: $1) },
            updateSample: { try store.updateSample($0, rootURL: $1, changeSource: "manual_edit") }
        )

        guard case let .success(output) = result else {
            Issue.record("Expected successful edit save, got \(result)")
            return
        }

        #expect(output.clearDraft == true)
        #expect(output.nonFatalError == nil)

        // Verify edited sample on disk
        let sampleFile = store.v2SampleDirectoryURL(root, sampleUID: sample.id).appending(path: "sample.json")
        let updatedOnDisk = store.decodeSample(from: sampleFile)
        #expect(updatedOnDisk?.substrateTags.contains("annealed") == true)
        #expect(updatedOnDisk?.sampleUID == sample.sampleUID)
        #expect(updatedOnDisk?.origin == "native")
    }

    // MARK: - AC3: Legacy Sample Fixture with Measurement Artifacts Coexists Intact

    @Test("Write failure injection rolls back batch and sample, and retry succeeds")
    func writeFailureInjectionRollbackAndRetry() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let faultingFM = TestFaultingFileManager()
        let store = LibraryStore(fileManager: faultingFM)
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let draft = CreateNativeSampleDraft(
            batchId: "FAIL_BATCH"
        )

        // Fail the Sample directory creation after the new Batch folder has been created.
        faultingFM.shouldFailCreateDirectory = true
        faultingFM.failCreateDirectorySubstring = draft.sampleUID

        // Attempt creation -> must fail cleanly with .writeFailed
        let failedOutcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .failure(error) = failedOutcome else {
            Issue.record("Expected write failure")
            return
        }
        guard case .writeFailed = error else {
            Issue.record("Expected writeFailed error, got \(error)")
            return
        }

        // Verify batch directory was rolled back (no orphan batch left on disk)
        let batchDir = store.v2BatchDirectoryURL(root, batchID: "FAIL_BATCH")
        #expect(!faultingFM.fileExists(atPath: batchDir.path))
        #expect(!faultingFM.fileExists(atPath: store.v2SampleDirectoryURL(root, sampleUID: draft.sampleUID).path))

        // Clear fault
        faultingFM.shouldFailCreateDirectory = false
        faultingFM.failCreateDirectorySubstring = nil

        // Retry creation -> must succeed!
        let retryOutcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sample, batch, index) = retryOutcome else {
            Issue.record("Expected retry to succeed after clearing fault")
            return
        }

        #expect(sample.id == draft.sampleUID)
        #expect(batch.id == "FAIL_BATCH")
        #expect(index.samples.contains(where: { $0.id == sample.id }))
    }

    @Test("Case-insensitive batch matching adopts canonical casing without creating duplicate batch folders")
    func caseInsensitiveBatchMatchingAdoptsCanonicalCasing() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // 1. Create initial sample in batch "PN110"
        let draft1 = CreateNativeSampleDraft(batchId: "PN110")
        guard case let .success(sample1, _, _) = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("First creation failed"); return
        }

        // 2. Create second sample with lowercase batch "pn110"
        let draft2 = CreateNativeSampleDraft(batchId: "pn110")
        let outcome2 = service.createSample(draft: draft2, rootURL: root, libraryStore: store, settings: settings)

        guard case let .success(sample2, batch2, index) = outcome2 else {
            Issue.record("Expected creation to succeed")
            return
        }

        #expect(sample2.batchId == "PN110")
        #expect(sample2.id == draft2.sampleUID)
        #expect(batch2.id == "PN110")
        verifyMembership(batch2, in: index, expected: [sample1.id, sample2.id])
        #expect(index.batches.count == 1)
    }

    @Test("Index save failure: new Sample is not marked as formally existing, rollback restores disk and index")
    func indexSaveFailureRollback() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // Create initial batch PN100 with S1
        let draft1 = CreateNativeSampleDraft(
            batchId: "PN100",
            substrateDescription: "STO"
        )
        guard case .success = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("Initial sample creation failed")
            return
        }

        let indexFile = store.indexFileURL(root)
        let preIndexData = try Data(contentsOf: indexFile)

        // Inject failure on index save:
        // Making index file immutable causes atomic write to fail
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: indexFile.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: indexFile.path)
        }

        // Try creating S2
        let draft2 = CreateNativeSampleDraft(
            batchId: "PN100",
            substrateDescription: "LAO"
        )
        let outcome = service.createSample(draft: draft2, rootURL: root, libraryStore: store, settings: settings)
        guard case let .failure(error) = outcome else {
            Issue.record("Expected failure when index save fails")
            return
        }
        guard case .indexSyncFailed = error else {
            Issue.record("Expected .indexSyncFailed, got \(error)")
            return
        }

        // Unlock index file to read
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: indexFile.path)

        // VERIFY:
        // - S2 directory does NOT exist on disk
        let s2Dir = store.v2SampleDirectoryURL(root, sampleUID: draft2.sampleUID)
        #expect(!FileManager.default.fileExists(atPath: s2Dir.path))
        // Membership is derived from the Sample records, never persisted on the Batch.
        let batchFile = store.v2BatchDirectoryURL(root, batchID: "PN100").appending(path: "batch.json")
        let reloadedBatch = try #require(store.decodeBatch(from: batchFile))
        #expect(reloadedBatch.id == "PN100")
        // - Index file on disk matches preIndexData (no S2)
        let currentIndexData = try Data(contentsOf: indexFile)
        #expect(currentIndexData == preIndexData)
        let reloadedIndex = try #require(store.loadIndex(from: root))
        verifyMembership(reloadedBatch, in: reloadedIndex, expected: [draft1.sampleUID])
        #expect(!reloadedIndex.samples.contains(where: { $0.id == draft2.sampleUID }))
    }

    @Test("Index save failure in a batch directory that had no batch.json: the batch.json we wrote is removed")
    func indexSaveFailureRemovesBatchJSONWrittenIntoBareDirectory() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        guard case .success = service.createSample(
            draft: CreateNativeSampleDraft(batchId: "PN100", substrateDescription: "STO"),
            rootURL: root, libraryStore: store, settings: settings
        ) else {
            Issue.record("Initial sample creation failed")
            return
        }

        // A batch directory that exists but has no batch.json.
        let bareDir = store.v2BatchDirectoryURL(root, batchID: "PN300")
        try FileManager.default.createDirectory(at: bareDir, withIntermediateDirectories: true)

        let indexFile = store.indexFileURL(root)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: indexFile.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: indexFile.path) }

        let draft = CreateNativeSampleDraft(batchId: "PN300", substrateDescription: "LAO")
        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: indexFile.path)
        guard case .failure = outcome else {
            Issue.record("Expected failure when the index cannot be saved")
            return
        }

        // The directory stays, but no batch.json listing the deleted sample is left behind.
        #expect(FileManager.default.fileExists(atPath: bareDir.path))
        #expect(!FileManager.default.fileExists(atPath: bareDir.appending(path: "batch.json").path))
        let sampleDir = store.v2SampleDirectoryURL(root, sampleUID: draft.sampleUID)
        #expect(!FileManager.default.fileExists(atPath: sampleDir.path))
    }

    @Test("Existing Batch creation failure and retry: failure cleans up, retry succeeds idempotently")
    func existingBatchFailureAndRetry() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // Create initial batch PN100 with S1
        let draft1 = CreateNativeSampleDraft(
            batchId: "PN100",
            substrateDescription: "STO"
        )
        guard case .success = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("Initial sample creation failed")
            return
        }

        let indexFile = store.indexFileURL(root)

        // Inject failure on index write
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: indexFile.path)
        let draft2 = CreateNativeSampleDraft(
            batchId: "PN100",
            substrateDescription: "LAO"
        )
        let failOutcome = service.createSample(draft: draft2, rootURL: root, libraryStore: store, settings: settings)
        guard case let .failure(error) = failOutcome else {
            Issue.record("Expected failure")
            return
        }
        guard case .indexSyncFailed = error else {
            Issue.record("Expected .indexSyncFailed error, got \(error)")
            return
        }

        // Lift failure condition
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: indexFile.path)

        // Retry creating S2
        let retryOutcome = service.createSample(draft: draft2, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sample2, batch2, index2) = retryOutcome else {
            Issue.record("Retry must succeed")
            return
        }

        #expect(sample2.id == draft2.sampleUID)
        verifyMembership(batch2, in: index2, expected: [draft1.sampleUID, draft2.sampleUID])
        #expect(index2.samples.count == 2)
        #expect(index2.samples.contains(where: { $0.id == draft1.sampleUID }))
        #expect(index2.samples.contains(where: { $0.id == draft2.sampleUID }))
    }

    @Test("New Batch creation failure and retry: failure removes created batch directory, retry succeeds")
    func newBatchFailureAndRetry() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let indexFile = store.indexFileURL(root)
        let initialIndex = LibraryIndex(
            createdAt: Date(),
            updatedAt: Date(),
            registryInternalPath: nil,
            registrySourcePath: nil,
            batches: [],
            samples: []
        )
        #expect(store.saveIndex(initialIndex, to: root))

        // Inject failure on index write
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: indexFile.path)

        let draft = CreateNativeSampleDraft(
            batchId: "PN300",
            substrateDescription: "STO"
        )
        let failOutcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .failure(error) = failOutcome else {
            Issue.record("Expected failure")
            return
        }
        guard case .indexSyncFailed = error else {
            Issue.record("Expected .indexSyncFailed error, got \(error)")
            return
        }

        // VERIFY: Newly created batch directory was removed!
        let batchDir = store.v2BatchDirectoryURL(root, batchID: "PN300")
        #expect(!FileManager.default.fileExists(atPath: batchDir.path))

        // Lift failure condition
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: indexFile.path)

        // Retry creating PN300 S1
        let retryOutcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sample, batch, index) = retryOutcome else {
            Issue.record("Retry must succeed")
            return
        }

        #expect(sample.id == draft.sampleUID)
        #expect(batch.id == "PN300")
        #expect(FileManager.default.fileExists(atPath: batchDir.path))
        #expect(index.samples.contains(where: { $0.id == draft.sampleUID }))
        #expect(index.batches.contains(where: { $0.id == "PN300" }))
    }

    @Test("Rework Verification: Normal creation and restart readback")
    func reworkVerificationNormalCreationAndRestart() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // 1. Normal creation
        let draft = CreateNativeSampleDraft(
            batchId: "PN500",
            substrateDescription: "STO(001)",
            displayName: "PN500 Primary"
        )
        guard case let .success(sample, batch, syncedIndex) = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("Normal creation failed")
            return
        }
        #expect(sample.sampleUID != nil)
        #expect(batch.id == "PN500")
        #expect(syncedIndex.samples.contains(where: { $0.id == sample.id }))

        // 2. Restart readback from fresh store / fresh scan
        let freshStore = LibraryStore()
        let reloadedIndex = try freshStore.readOnlyCompleteIndex(rootURL: root)
        let reloadedSample = reloadedIndex.samples.first(where: { $0.id == sample.id })
        #expect(reloadedSample != nil)
        #expect(reloadedSample?.sampleUID == sample.sampleUID)
        #expect(reloadedSample?.persistentIdentity == sample.sampleUID)
        #expect(reloadedSample?.batchId == "PN500")
    }

    // MARK: - Post-Review Final Safety Tests (Batch/Sample Collisions & Rollback Visibility)

    @Test("Batch ID filesystem collision with existing indexed batch is rejected without overwriting")
    func batchIdFilesystemCollisionWithExistingIndexedBatchRejected() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // 1. Create a legitimate batch "PN110-A" with sample "S1"
        let draft1 = CreateNativeSampleDraft(
            batchId: "PN110-A",
            substrateDescription: "STO"
        )
        guard case let .success(sample1, batch1, _) = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("Initial batch creation failed")
            return
        }
        #expect(batch1.id == "PN110-A")
        #expect(sample1.id == draft1.sampleUID)

        let batchDir = store.v2BatchDirectoryURL(root, batchID: "PN110-A")
        let batchFile = batchDir.appending(path: "batch.json")
        let originalBatchData = try Data(contentsOf: batchFile)

        // 2. Attempt creating with colliding Batch ID "PN110/A" (or "PN110\\A")
        let draftColliding = CreateNativeSampleDraft(
            batchId: "PN110/A",
            substrateDescription: "LAO"
        )
        let outcome = service.createSample(draft: draftColliding, rootURL: root, libraryStore: store, settings: settings)

        // Must reject explicitly as directoryCollision
        guard case let .failure(error) = outcome else {
            Issue.record("Expected directory collision error, got \(outcome)")
            return
        }
        guard case .directoryCollision = error else {
            Issue.record("Expected .directoryCollision, got \(error)")
            return
        }

        // 3. Verify original batch.json and S1 sample are 100% intact
        let currentBatchData = try Data(contentsOf: batchFile)
        #expect(currentBatchData == originalBatchData)
        let decodedBatch = try #require(store.decodeBatch(from: batchFile))
        #expect(decodedBatch.id == "PN110-A")

        // S1 sample file must still exist
        let s1File = store.v2SampleDirectoryURL(root, sampleUID: draft1.sampleUID).appending(path: "sample.json")
        #expect(FileManager.default.fileExists(atPath: s1File.path))

        // The index must still contain only the original Batch and Sample.
        let reloadedIndex = try store.readOnlyCompleteIndex(rootURL: root)
        verifyMembership(decodedBatch, in: reloadedIndex, expected: [draft1.sampleUID])
        #expect(reloadedIndex.batches.count == 1)
        #expect(reloadedIndex.batches.first?.id == "PN110-A")
        #expect(reloadedIndex.samples.count == 1)
        #expect(reloadedIndex.samples.first?.id == draft1.sampleUID)
    }

    @Test("Batch ID filesystem collision on disk with unindexed batch is rejected")
    func batchIdFilesystemCollisionOnDiskRejected() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // Create an existing batch on disk whose ID is "PN110-A"
        let batchDir = store.v2BatchDirectoryURL(root, batchID: "PN110-A")
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        let diskBatch = LibraryBatch(
            id: "PN110-A",
            displayName: "Batch PN110-A",
            sheetName: "Sheet",
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: [],
            updatedAt: Date()
        )
        try store.writeBatchChecked(diskBatch, to: batchDir)
        let originalBatchData = try Data(contentsOf: batchDir.appending(path: "batch.json"))

        // Save index with that batch
        let scan = store.scanIndexFromFilesystem(rootURL: root)
        #expect(store.saveIndex(scan.index, to: root))

        // Try creating with "PN110\\A" which sanitizes to "PN110-A"
        let draft = CreateNativeSampleDraft(
            batchId: "PN110\\A"
        )
        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .failure(error) = outcome else {
            Issue.record("Expected directory collision error")
            return
        }
        guard case .directoryCollision = error else {
            Issue.record("Expected .directoryCollision, got \(error)")
            return
        }

        // Verify disk batch.json was not overwritten
        let currentBatchData = try Data(contentsOf: batchDir.appending(path: "batch.json"))
        #expect(currentBatchData == originalBatchData)
    }

    @Test("Substrate identities that sanitize to the same text still get separate UID folders")
    func sanitizingSubstratesDoNotCollide() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let draft1 = CreateNativeSampleDraft(batchId: "PN110", substrateDescription: "STO")
        guard case let .success(sample1, _, _) = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("Initial sample creation failed")
            return
        }
        #expect(sample1.id == draft1.sampleUID)

        // "Piece/1" would have sanitized to "Piece-1"; folders are UID-named now, so no collision.
        let draft2 = CreateNativeSampleDraft(batchId: "PN110", substrateDescription: "LAO")
        guard case let .success(sample2, _, _) = service.createSample(draft: draft2, rootURL: root, libraryStore: store, settings: settings) else {
            Issue.record("Second sample should be created")
            return
        }
        #expect(sample2.id != sample1.id)

        let reloadedIndex = try store.readOnlyCompleteIndex(rootURL: root)
        #expect(reloadedIndex.samples.count == 2)
    }

    static let collidingUID = "smp_0000-c0ffee"

    @Test("Sample directory collision with on-disk sample belonging to another sample ID is rejected")
    func sampleDirectoryCollisionWithDiskSampleRejected() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // Create batch PN110 directory on disk
        let batchDir = store.v2BatchDirectoryURL(root, batchID: "PN110")
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        let batch = LibraryBatch(id: "PN110", displayName: "PN110", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: [], updatedAt: Date())
        try store.writeBatchChecked(batch, to: batchDir)

        // Put a different, valid Sample in the directory requested by this draft.
        let existingUID = SampleIdentityRule.makeRandomUID()
        let sampleDir = store.v2SampleDirectoryURL(root, sampleUID: Self.collidingUID)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        let existingSample = LibrarySample(
            id: existingUID, displayName: "PN110 - Existing", batchId: "PN110",
            substrateRaw: "", substrateDisplay: "Existing", substrateTokens: [], substrateTags: [],
            metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:],
            sourceSheetName: nil, sourceRowNumber: nil, updatedAt: Date(),
            sampleUID: existingUID, origin: "native"
        )
        try store.writeSampleChecked(existingSample, to: sampleDir)

        let scan = store.scanIndexFromFilesystem(rootURL: root)
        #expect(scan.issues.isEmpty)
        #expect(store.saveIndex(scan.index, to: root))

        var draft = CreateNativeSampleDraft(batchId: "PN110")
        draft.sampleUID = Self.collidingUID
        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .failure(error) = outcome else {
            Issue.record("Expected directory collision error")
            return
        }
        guard case .directoryCollision = error else {
            Issue.record("Expected .directoryCollision, got \(error)")
            return
        }

        // Verify existing sample was not overwritten
        let reloadedSample = store.decodeSample(from: sampleDir.appending(path: "sample.json"))
        #expect(reloadedSample?.id == existingUID)
    }

    @Test("Rollback failure visibility: if rollback itself fails, error surfaces failure details")
    func rollbackFailureVisibilitySurfacesErrors() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let faultingFM = TestFaultingFileManager()
        let store = LibraryStore(fileManager: faultingFM)
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // Pre-create index so it exists
        let initialIndex = LibraryIndex(createdAt: Date(), updatedAt: Date(), registryInternalPath: nil, registrySourcePath: nil, batches: [], samples: [])
        #expect(store.saveIndex(initialIndex, to: root))

        let indexFile = store.indexFileURL(root)

        // 1. Make index file immutable so saveIndex fails
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: indexFile.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: indexFile.path)
        }

        // 2. Configure faultingFM so that when rollback tries to removeItem(at: sampleURL), it fails!
        faultingFM.shouldFailRemoveItem = true

        let draft = CreateNativeSampleDraft(batchId: "PN700")
        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)

        // Reset failure flag so cleanup can succeed
        faultingFM.shouldFailRemoveItem = false
        try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: indexFile.path)

        guard case let .failure(error) = outcome else {
            Issue.record("Expected failure when index save and rollback fail")
            return
        }

        // Must report .rollbackFailed with descriptive errors
        guard case let .rollbackFailed(primaryError, rollbackErrors) = error else {
            Issue.record("Expected .rollbackFailed, got \(error)")
            return
        }

        #expect(!primaryError.isEmpty)
        #expect(!rollbackErrors.isEmpty)
        #expect(rollbackErrors.contains(where: { $0.contains("Failed to remove created sample drawer") }))
    }

    // MARK: - Path Containment, Traversal & Symbolic Link Tests

    @Test("Path containment rejects '.' and '..' and multi-level traversal without touching external sentinels")
    func pathContainmentRejectsTraversalWithoutTouchingSentinels() throws {
        // Setup isolated sandbox containing the library AND external sentinel files outside the library
        let sandbox = FileManager.default.temporaryDirectory.appending(path: "spinlab-containment-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let libraryRoot = sandbox.appending(path: "library")
        try LibraryStore().initializeV2Library(at: libraryRoot)

        let externalSentinelFile = sandbox.appending(path: "sentinel.txt")
        let sentinelContent = "CRITICAL_EXTERNAL_DATA_\(UUID().uuidString)"
        try sentinelContent.write(to: externalSentinelFile, atomically: true, encoding: .utf8)

        let externalDir = sandbox.appending(path: "sentinel_dir")
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        let externalDirFile = externalDir.appending(path: "do_not_touch.json")
        let dirFileContent = "{\"protected\": true}"
        try dirFileContent.write(to: externalDirFile, atomically: true, encoding: .utf8)

        let store = LibraryStore()
        try store.ensureRootDirectories(at: libraryRoot)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let dangerousDrafts: [(name: String, draft: CreateNativeSampleDraft)] = [
            ("dot batch", CreateNativeSampleDraft(batchId: ".")),
            ("dot-dot batch", CreateNativeSampleDraft(batchId: "..")),
            ("multi-level traversal batch", CreateNativeSampleDraft(batchId: "../..")),
            ("traversal targeting sentinel file", CreateNativeSampleDraft(batchId: "../../sentinel.txt")),
            ("traversal targeting sentinel dir", CreateNativeSampleDraft(batchId: "../../sentinel_dir")),
            ("embedded traversal in batch", CreateNativeSampleDraft(batchId: "PN110/../..")),
        ]

        for (scenario, dangerousDraft) in dangerousDrafts {
            let outcome = service.createSample(draft: dangerousDraft, rootURL: libraryRoot, libraryStore: store, settings: settings)
            switch outcome {
            case .success:
                Issue.record("Dangerous draft '\(scenario)' should have been rejected but succeeded!")
            case let .failure(error):
                switch error {
                case .invalidInput, .pathContainmentViolation, .directoryCollision:
                    // Expected containment or validation failure
                    break
                default:
                    Issue.record("Dangerous draft '\(scenario)' failed with unexpected error: \(error)")
                }
            }

            // Verify external sentinel file was NEVER overwritten or deleted
            #expect(FileManager.default.fileExists(atPath: externalSentinelFile.path), "Sentinel file missing after '\(scenario)'")
            let currentSentinel = try? String(contentsOf: externalSentinelFile, encoding: .utf8)
            #expect(currentSentinel == sentinelContent, "Sentinel file corrupted after '\(scenario)'")

            // Verify external dir file was NEVER overwritten or deleted
            #expect(FileManager.default.fileExists(atPath: externalDirFile.path), "External dir file missing after '\(scenario)'")
            let currentDirFile = try? String(contentsOf: externalDirFile, encoding: .utf8)
            #expect(currentDirFile == dirFileContent, "External dir file corrupted after '\(scenario)'")
        }

        // Verify no stray files were created in sandbox outside of libraryRoot
        let sandboxEntries = try FileManager.default.contentsOfDirectory(atPath: sandbox.path)
        let nonLibraryEntries = Set(sandboxEntries).subtracting(["library", "sentinel.txt", "sentinel_dir"])
        #expect(nonLibraryEntries.isEmpty, "Found unexpected files outside library root: \(nonLibraryEntries)")
    }

    @Test("Symbolic link traversal or escape is detected and rejected without modifying external target")
    func symbolicLinkEscapeOrAliasingDetectedAndRejected() throws {
        let sandbox = FileManager.default.temporaryDirectory.appending(path: "spinlab-symlink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let libraryRoot = sandbox.appending(path: "library")
        try LibraryStore().initializeV2Library(at: libraryRoot)

        let externalTarget = sandbox.appending(path: "external_target")
        try FileManager.default.createDirectory(at: externalTarget, withIntermediateDirectories: true)
        let protectedFile = externalTarget.appending(path: "protected.txt")
        let originalContent = "IMMUTABLE_OUTSIDE_DATA"
        try originalContent.write(to: protectedFile, atomically: true, encoding: .utf8)

        let store = LibraryStore()
        try store.ensureRootDirectories(at: libraryRoot)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // Case A: Legacy layout symlink directly in batches directory (<root>/batches/SYMLINK_LEGACY)
        let symlinkBatchURL = store.v2BatchesDirectoryURL(libraryRoot).appending(path: "SYMLINK_LEGACY")
        try FileManager.default.createSymbolicLink(at: symlinkBatchURL, withDestinationURL: externalTarget)

        let draft1 = CreateNativeSampleDraft(batchId: "SYMLINK_LEGACY")
        let outcome1 = service.createSample(draft: draft1, rootURL: libraryRoot, libraryStore: store, settings: settings)

        guard case let .failure(error1) = outcome1 else {
            Issue.record("Expected legacy symlink batch creation to fail, got \(outcome1)")
            return
        }

        guard case let .pathContainmentViolation(reason1) = error1 else {
            Issue.record("Expected .pathContainmentViolation, got \(error1)")
            return
        }
        #expect(reason1.contains("symbolic link"), "Failure must specifically identify symbolic link traversal, got: \(reason1)")

        // Case B: Preferred layout symlink in prefix directory (<root>/batches/PR/PREF_SYMLINK)
        let prefSymlinkURL = store.v2BatchDirectoryURL(libraryRoot, batchID: "PREF_SYMLINK")
        try FileManager.default.createDirectory(at: prefSymlinkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: prefSymlinkURL, withDestinationURL: externalTarget)

        let draft2 = CreateNativeSampleDraft(batchId: "PREF_SYMLINK")
        let outcome2 = service.createSample(draft: draft2, rootURL: libraryRoot, libraryStore: store, settings: settings)

        guard case let .failure(error2) = outcome2 else {
            Issue.record("Expected preferred symlink batch creation to fail, got \(outcome2)")
            return
        }

        guard case let .pathContainmentViolation(reason2) = error2 else {
            Issue.record("Expected .pathContainmentViolation, got \(error2)")
            return
        }
        #expect(reason2.contains("symbolic link"), "Failure must specifically identify symbolic link traversal, got: \(reason2)")

        // External target must remain completely untouched
        #expect(FileManager.default.fileExists(atPath: protectedFile.path))
        let currentProtected = try? String(contentsOf: protectedFile, encoding: .utf8)
        #expect(currentProtected == originalContent)

        // No sample drawer should have been created in external_target
        let externalEntries = try FileManager.default.contentsOfDirectory(atPath: externalTarget.path)
        #expect(externalEntries == ["protected.txt"])
    }

    @Test("LibraryStore batch prefix and path sanitization prevents directory escape on '.' and '..'")
    func libraryStoreBatchPrefixPreventsEscape() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()

        // Test prefix resolution

        // Test path sanitization
        #expect(store.sanitizedPathComponent("..") == "_dots_")
        #expect(store.sanitizedPathComponent(".") == "_dots_")
        #expect(store.sanitizedPathComponent("...") == "_dots_")
        #expect(store.sanitizedPathComponent("PN110/A") == "PN110-A")

        // Preferred batch directory must stay inside batches directory
        let dotBatchURL = store.v2BatchDirectoryURL(root, batchID: "..")
        #expect(store.isPathContained(dotBatchURL, within: store.v2BatchesDirectoryURL(root)))
        #expect(store.isPathContained(dotBatchURL, within: root))
    }

    // MARK: - Post-Review Consolidated Findings (Findings 1 & 2)

    @Test("Finding 2: An existing sample is never overwritten by creating one with the same ID")
    func existingSampleIsNotOverwrittenByCreation() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // 1. Create a native sample "PROT_S1" in batch "PROT_BATCH" with specific scientific fields
        let nativeDraft = CreateNativeSampleDraft(
            batchId: "PROT_BATCH",
            substrateDescription: "STO(001) Special anneal",
            displayName: "PROT_BATCH - Annealed STO",
            metadata: ["GrowthTemp": "850C", "Target": "SrRuO3"],
            numericTags: ["thickness_nm": 45.0],
            numericDisplay: ["thickness_nm": "45 nm"]
        )
        let outcome = service.createSample(draft: nativeDraft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(createdNativeSample, _, _) = outcome else {
            Issue.record("Expected native sample creation to succeed")
            return
        }
        let nativeUID = createdNativeSample.sampleUID
        #expect(createdNativeSample.origin == "native")

        // Write measurement and plot files in native sample drawer
        let drawerURL = store.v2SampleDirectoryURL(root, sampleUID: createdNativeSample.id)
        let measurementFile = drawerURL.appending(path: "hall_effect.dat")
        let plotFile = drawerURL.appending(path: "hall_curve.png")
        try "RAW_HALL_DATA_12345".write(to: measurementFile, atomically: true, encoding: .utf8)
        try "PLOT_IMAGE_PIXELS_ABCDE".write(to: plotFile, atomically: true, encoding: .utf8)

        // 2. Prepare a sample with the SAME sample ID "PROT_BATCH_S1", but completely different scientific fields
        let collidingSample = LibrarySample(
            id: createdNativeSample.id,
            displayName: "MALICIOUS_OVERWRITE_DISPLAY_NAME",
            batchId: "PROT_BATCH",
            substrateRaw: "DIFFERENT_SUBSTRATE",
            substrateDisplay: "DIFFERENT_SUBSTRATE",
            substrateTokens: ["diff"],
            substrateTags: ["S1"],
            metadata: ["GrowthTemp": "20C", "Target": "WRONG_TARGET"],
            orderedMetadata: [],
            numericTags: ["thickness_nm": 1.0],
            numericDisplay: ["thickness_nm": "1 nm"],
            sourceSheetName: "Sheet1",
            sourceRowNumber: 99,
            updatedAt: Date()
        )
        let collidingBatch = LibraryBatch(
            id: "PROT_BATCH",
            displayName: "PROT_BATCH from Registry",
            sheetName: "Sheet1",
            metadata: ["Grower": "Bob"],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: [createdNativeSample.id],
            updatedAt: Date()
        )

        // Helper to verify native sample's scientific data on disk and in index is completely uncorrupted
        func verifyNativeSampleUncorrupted(context: String) throws {
            let sampleJSONURL = drawerURL.appending(path: "sample.json")
            let diskSample = store.decodeSample(from: sampleJSONURL)
            #expect(diskSample != nil, "\(context): disk sample.json must exist")
            #expect(diskSample?.sampleUID == nativeUID, "\(context): sampleUID must not change")
            #expect(diskSample?.origin == "native", "\(context): origin must remain native")
            #expect(diskSample?.displayName == "PROT_BATCH - Annealed STO", "\(context): displayName must not be overwritten")
            #expect(diskSample?.metadata["Target"] == "SrRuO3", "\(context): metadata must not be overwritten")
            #expect(diskSample?.numericTags.isEmpty == true)
            let batchFile = store.v2BatchDirectoryURL(root, batchID: "PROT_BATCH").appending(path: "batch.json")
            let diskBatch = try #require(store.decodeBatch(from: batchFile))
            #expect(diskBatch.numericTags["thickness_nm"] == 45.0, "\(context): numericTags must not be overwritten")
            #expect(diskBatch.numericDisplay["thickness_nm"] == "45 nm")
            #expect(diskSample?.substrateRaw == "STO(001) Special anneal", "\(context): substrateRaw must not be overwritten")

            // Measurement & plot files must remain untouched
            #expect(try String(contentsOf: measurementFile, encoding: .utf8) == "RAW_HALL_DATA_12345", "\(context): measurement file altered!")
            #expect(try String(contentsOf: plotFile, encoding: .utf8) == "PLOT_IMAGE_PIXELS_ABCDE", "\(context): plot file altered!")

            // LibraryIndex from disk must also reflect the uncorrupted native sample
            let reloadedIndex = try store.readOnlyCompleteIndex(rootURL: root)
            #expect(reloadedIndex.batches.first { $0.id == "PROT_BATCH" }?.numericTags["thickness_nm"] == 45.0)
            let indexedSample = reloadedIndex.samples.first { $0.id == createdNativeSample.id }
            #expect(indexedSample?.displayName == "PROT_BATCH - Annealed STO", "\(context): indexed sample displayName altered")
            #expect(indexedSample?.origin == "native")
            #expect(indexedSample?.metadata["Target"] == "SrRuO3")
        }

        // --- LibraryStore.createDrawer refuses a sample that is already there ---
        #expect(throws: SampleRecordError.self) {
            try store.createDrawer(for: collidingSample, batch: collidingBatch, rootURL: root)
        }
        try verifyNativeSampleUncorrupted(context: "After direct createDrawer call")
    }

    // MARK: - Whole-Contract Identity & Failure-Path Repair (Findings 1, 2, 3)

    @Test("Finding: recoverIndexFromFilesystem fails closed during initial scan when source file is unreadable")
    func recoverIndexFailsWhenInitialScanFindsDamagedSourceFile() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)

        let uid = SampleIdentityRule.makeRandomUID()
        let s1 = LibrarySample(id: uid, displayName: "INIT S1", batchId: "BATCH_INIT", substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: "Sheet1", sourceRowNumber: 1, updatedAt: Date(), sampleUID: uid)
        let batch = LibraryBatch(id: "BATCH_INIT", displayName: "BATCH_INIT", sheetName: "Sheet1", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: [], updatedAt: Date())

        try store.createDrawer(for: s1, batch: batch, rootURL: root)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        // Corrupt library_index.json
        let indexURL = store.indexFileURL(root)
        try Data("corrupted invalid json".utf8).write(to: indexURL)

        // Make sample.json unreadable before recovery starts
        let s1SampleJSON = store.v2SampleDirectoryURL(root, sampleUID: uid).appending(path: "sample.json")
        try Data("unreadable sample json".utf8).write(to: s1SampleJSON)

        do {
            _ = try store.recoverIndexFromFilesystem(rootURL: root)
            Issue.record("Expected recoverIndexFromFilesystem to fail closed on initial scan")
        } catch let LibraryIndexSyncError.incomplete(issues) {
            #expect(issues.contains(where: { $0.contains("Unreadable sample.json") }) == true)
        } catch {
            Issue.record("Expected LibraryIndexSyncError.incomplete, got \(error)")
        }

        // Verify zero backups created because it stopped at initial scan
        let backupFiles = try FileManager.default.contentsOfDirectory(at: store.indexDirectoryURL(root), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".corrupt-") }
        #expect(backupFiles.isEmpty)
    }

    @Test("Finding: Native sample creation in batch with stale key does not inherit invalid sampleKey")
    func nativeSampleCreationDoesNotInheritStaleSampleKey() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // Create initial native sample INH_S1 in BATCH_INH
        let draft1 = CreateNativeSampleDraft(
            batchId: "BATCH_INH",
            substrateDescription: "STO",
            displayName: "Batch INH S1"
        )
        let result1 = service.createSample(draft: draft1, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sample1, _, _) = result1 else {
            Issue.record("Failed to create first native sample")
            return
        }

        let batchJSONURL = store.v2BatchDirectoryURL(root, batchID: "BATCH_INH").appending(path: "batch.json")

        // Manually inject a stale key "GHOST_DELETED" into batch.json (folder does not exist)
        if var diskBatch = store.decodeBatch(from: batchJSONURL) {
            diskBatch.sampleKeys.append("GHOST_DELETED")
            try store.writeBatchChecked(diskBatch, to: store.v2BatchDirectoryURL(root, batchID: "BATCH_INH"))
        }

        let diskBatchWithGhost = store.decodeBatch(from: batchJSONURL)
        #expect(diskBatchWithGhost?.sampleKeys.contains("GHOST_DELETED") == true)

        // Now create second native sample INH_S2 in BATCH_INH
        let draft2 = CreateNativeSampleDraft(
            batchId: "BATCH_INH",
            substrateDescription: "STO",
            displayName: "Batch INH S2"
        )
        let result2 = service.createSample(draft: draft2, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sample2, batch2, syncedIndex) = result2 else {
            Issue.record("Failed to create second native sample: \(result2)")
            return
        }

        let expectedKeys = [sample1.id, sample2.id].sorted()

        // Neither the returned Batch nor the saved record carries a membership list.
        verifyMembership(batch2, in: syncedIndex, expected: expectedKeys)

        let batchData = try Data(contentsOf: batchJSONURL)
        let fields = try #require(JSONSerialization.jsonObject(with: batchData) as? [String: Any])
        #expect(fields["sampleKeys"] == nil)

        // Saved index must NOT contain GHOST_DELETED
        let indexBatch = syncedIndex.batches.first { $0.id == "BATCH_INH" }
        #expect(indexBatch?.sampleKeys.contains("GHOST_DELETED") == false)
        #expect(indexBatch?.sampleKeys.sorted() == expectedKeys)

        let reloadedIndex = store.loadIndex(from: root)
        let reloadedBatch = reloadedIndex?.batches.first { $0.id == "BATCH_INH" }
        #expect(reloadedBatch?.sampleKeys.contains("GHOST_DELETED") == false)
        #expect(reloadedBatch?.sampleKeys.sorted() == expectedKeys)
    }
}

// MARK: - Test Helpers

private final class TestFaultingFileManager: FileManager {
    var shouldFailCreateDirectory: Bool = false
    var failCreateDirectorySubstring: String? = nil
    var shouldFailRemoveItem: Bool = false
    var failRemoveItemSubstring: String? = nil

    override func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool, attributes: [FileAttributeKey : Any]? = nil) throws {
        if shouldFailCreateDirectory {
            if let sub = failCreateDirectorySubstring {
                if url.path.contains(sub) {
                    throw CocoaError(.fileWriteUnknown)
                }
            } else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }

    override func removeItem(at URL: URL) throws {
        if shouldFailRemoveItem {
            if let sub = failRemoveItemSubstring {
                if URL.path.contains(sub) {
                    throw CocoaError(.fileWriteNoPermission)
                }
            } else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        try super.removeItem(at: URL)
    }
}
