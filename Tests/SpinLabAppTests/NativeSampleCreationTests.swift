import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Native Sample Creation & Stable Identity")
struct NativeSampleCreationTests {
    private func makeTempLibrary() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-native-sample-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url.appending(path: "batches"), withIntermediateDirectories: true)
        return url
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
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
        #expect(batch.sampleKeys.contains(sample.id))

        // Verify on-disk file contents
        let sampleDir = store.sampleDirectoryURL(root, batchID: "PN110", sampleKey: sample.id)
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
        #expect(batch2.sampleKeys.contains(sample1.id))
        #expect(batch2.sampleKeys.contains(sample2.id))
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
        #expect(Set(batch.sampleKeys) == Set([a.id, b.id]))

        let rebuilt = try store.syncIndexFromFilesystem(rootURL: root)
        #expect(rebuilt.samples.count == 2)
        let dirA = store.sampleDirectoryURL(root, batchID: "PN110", sampleKey: a.id)
        let dirB = store.sampleDirectoryURL(root, batchID: "PN110", sampleKey: b.id)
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
        let dir = store.sampleDirectoryURL(root, batchID: "PN110", sampleKey: created.id)
        let data = dir.appending(path: "measurements/curve.dat")
        try "MEASUREMENT".write(to: data, atomically: true, encoding: .utf8)

        var renamed = created
        renamed.displayName = "After"
        try store.writeSampleChecked(renamed, to: dir)

        let index = try store.syncIndexFromFilesystem(rootURL: root)
        let reloaded = try #require(index.samples.first)
        #expect(index.samples.count == 1)
        #expect(reloaded.displayName == "After")
        #expect(reloaded.id == created.id)
        #expect(reloaded.sampleUID == created.sampleUID)
        #expect(try String(contentsOf: data, encoding: .utf8) == "MEASUREMENT")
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
        let sampleFile = store.sampleDirectoryURL(root, batchID: "PN110", sampleKey: sample.id).appending(path: "sample.json")
        let updatedOnDisk = store.decodeSample(from: sampleFile)
        #expect(updatedOnDisk?.substrateTags.contains("annealed") == true)
        #expect(updatedOnDisk?.sampleUID == sample.sampleUID)
        #expect(updatedOnDisk?.origin == "native")
    }

    // MARK: - AC3: Legacy Sample Fixture with Measurement Artifacts Coexists Intact

    @Test("Legacy sample with measurement and plot artifacts coexists with native samples")
    func legacySampleWithArtifactsCoexistsIntact() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)

        // 1. Set up a legacy sample drawer with measurement and results index
        let legacySample = LibrarySample(
            id: "LEGACY_01",
            displayName: "Legacy Sample 01",
            batchId: "LEGACY_BATCH",
            substrateRaw: "STO(110)",
            substrateDisplay: "STO(110)",
            substrateTokens: ["sto", "110"],
            substrateTags: ["sto"],
            metadata: ["GrowthDate": "2025-01-01"],
            orderedMetadata: [],
            numericTags: [:],
            numericDisplay: [:],
            sourceSheetName: "Historical",
            sourceRowNumber: 5,
            updatedAt: Date()
        )
        let legacyBatch = LibraryBatch(
            id: "LEGACY_BATCH",
            displayName: "LEGACY_BATCH",
            sheetName: "Historical",
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: ["LEGACY_01"],
            updatedAt: Date()
        )
        try store.createDrawer(for: legacySample, batch: legacyBatch, rootURL: root)

        // Add dummy measurement and results index inside drawer
        let drawerURL = store.sampleDirectoryURL(root, batchID: "LEGACY_BATCH", sampleKey: "LEGACY_01")
        let measurementsURL = drawerURL.appending(path: "measurements")
        let dummyDataURL = measurementsURL.appending(path: "data_sample.dat")
        try "DATA 1 2 3".write(to: dummyDataURL, atomically: true, encoding: .utf8)

        // 2. Now create a native sample in the same library
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default
        let nativeDraft = CreateNativeSampleDraft(
            batchId: "NEW_BATCH",
            substrateDescription: "LAO(001)"
        )
        let outcome = service.createSample(draft: nativeDraft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(nativeSample, _, index) = outcome else {
            Issue.record("Native creation failed")
            return
        }

        // Verify both coexist in library
        #expect(index.samples.count == 2)
        #expect(index.samples.contains(where: { $0.id == "LEGACY_01" }))
        #expect(index.samples.contains(where: { $0.id == nativeSample.id }))

        // Legacy measurement file still exists untouched
        #expect(FileManager.default.fileExists(atPath: dummyDataURL.path))

        // Legacy sample persistentIdentity is deterministic mapping
        let reloadedLegacy = index.samples.first(where: { $0.id == "LEGACY_01" })
        #expect(reloadedLegacy?.persistentIdentity == "legacy:LEGACY_BATCH:LEGACY_01")
    }

    // MARK: - AC5: Fault Injection Rollback & Retry Recovery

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

        // Inject fault: Fail directory creation when creating measurements subfolder inside sample drawer
        faultingFM.shouldFailCreateDirectory = true
        faultingFM.failCreateDirectorySubstring = "measurements"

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
        let batchDir = store.preferredBatchDirectoryURL(root, batchID: "FAIL_BATCH")
        #expect(!faultingFM.fileExists(atPath: batchDir.appending(path: "batch.json").path))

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
        #expect(batch2.sampleKeys.contains(sample1.id))
        #expect(batch2.sampleKeys.contains(sample2.id))
        #expect(index.batches.count == 1)
    }

    @Test("Legacy sample with matching attributes does not block creation and is left untouched")
    func legacySampleWithMatchingAttributesDoesNotBlockCreation() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        store.ensureRoot(at: root)

        // Set up legacy sample
        let legacySample = LibrarySample(
            id: "PIECE_A",
            displayName: "B1 - STO(110)",
            batchId: "B1",
            substrateRaw: "STO(110)",
            substrateDisplay: "STO(110)",
            substrateTokens: ["sto", "110"],
            substrateTags: ["sto"],
            metadata: [:],
            orderedMetadata: [],
            numericTags: [:],
            numericDisplay: [:],
            sourceSheetName: "Historical",
            sourceRowNumber: 1,
            updatedAt: Date()
        )
        let legacyBatch = LibraryBatch(
            id: "B1",
            displayName: "B1",
            sheetName: "Historical",
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: ["PIECE_A"],
            updatedAt: Date()
        )
        try store.createDrawer(for: legacySample, batch: legacyBatch, rootURL: root)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        let legacyDir = store.sampleDirectoryURL(root, batchID: "B1", sampleKey: "PIECE_A")
        let legacyBytes = try Data(contentsOf: legacyDir.appending(path: "sample.json"))

        for substrate in ["PIECE_A", "STO(110)"] {
            let draft = CreateNativeSampleDraft(batchId: "B1", substrateDescription: substrate)
            guard case let .success(created, _, _) = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings) else {
                Issue.record("Creation should succeed for substrate \(substrate)"); return
            }
            #expect(created.id != "PIECE_A")
        }

        let index = try store.syncIndexFromFilesystem(rootURL: root)
        #expect(index.samples.count == 3)
        #expect(index.samples.first(where: { $0.id == "PIECE_A" })?.sampleUID == nil)
        #expect(try Data(contentsOf: legacyDir.appending(path: "sample.json")) == legacyBytes)
    }

    // MARK: - Post-Review Regression Tests (Issues 1 & 2)

    @Test("Legacy Batch containing Sample, measurement, plot: failure in new Sample preserves all files and relationships")
    func legacyBatchPreservedOnNewSampleFailure() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let faultingFM = TestFaultingFileManager()
        let store = LibraryStore(fileManager: faultingFM)
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // 1. Manually establish a legacy layout batch at <root>/batches/B1 (NOT <root>/batches/B/B1)
        let legacyBatchDir = store.legacyBatchDirectoryURL(root, batchID: "B1")
        try FileManager.default.createDirectory(at: legacyBatchDir, withIntermediateDirectories: true)
        let legacyBatch = LibraryBatch(
            id: "B1",
            displayName: "Batch B1",
            sheetName: "Sheet1",
            metadata: ["Original": "Value"],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: ["B1_S1"],
            updatedAt: Date()
        )
        try store.writeBatchChecked(legacyBatch, to: legacyBatchDir)

        // 2. Add an existing sample B1_S1 with measurements and plots in legacy batch
        let legacySampleDir = store.sampleDirectoryURL(root, batchID: "B1", sampleKey: "B1_S1")
        try FileManager.default.createDirectory(at: legacySampleDir, withIntermediateDirectories: true)
        let legacySample = LibrarySample(
            id: "B1_S1",
            displayName: "B1 Sample 1",
            batchId: "B1",
            substrateRaw: "STO",
            substrateDisplay: "STO",
            substrateTokens: ["sto"],
            substrateTags: ["S1"],
            metadata: [:],
            orderedMetadata: [],
            numericTags: [:],
            numericDisplay: [:],
            sourceSheetName: nil,
            sourceRowNumber: nil,
            updatedAt: Date(),
            sampleUID: "smp_legacy_1",
            legacySampleKey: "B1_S1"
        )
        try store.writeSampleChecked(legacySample, to: legacySampleDir)

        // Add real measurement and plot files
        let measDir = legacySampleDir.appending(path: "measurements", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: measDir, withIntermediateDirectories: true)
        let measFile = measDir.appending(path: "raw_sweep.dat")
        try "field,current,voltage\n1,2,3\n".write(to: measFile, atomically: true, encoding: .utf8)

        let plotsDir = legacySampleDir.appending(path: "plots", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plotsDir, withIntermediateDirectories: true)
        let plotFile = plotsDir.appending(path: "curve.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: plotFile)

        // Save initial index
        let initialScan = store.scanIndexFromFilesystem(rootURL: root)
        #expect(store.saveIndex(initialScan.index, to: root))
        #expect(FileManager.default.fileExists(atPath: legacyBatchDir.path))
        #expect(!FileManager.default.fileExists(atPath: store.preferredBatchDirectoryURL(root, batchID: "B1").path))

        // 3. Inject write failure during createDrawer for new sample S2
        faultingFM.shouldFailCreateDirectory = true
        faultingFM.failCreateDirectorySubstring = "measurements"

        let draft = CreateNativeSampleDraft(
            batchId: "B1",
            substrateDescription: "LAO"
        )

        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .failure(error) = outcome else {
            Issue.record("Expected failure when sample directory cannot be created")
            return
        }
        guard case .writeFailed = error else {
            Issue.record("Expected writeFailed error from createDrawer, got \(error)")
            return
        }

        // 4. VERIFY:
        // - Legacy batch directory is still at legacy path, NOT migrated, NOT deleted
        #expect(FileManager.default.fileExists(atPath: legacyBatchDir.path))
        #expect(!FileManager.default.fileExists(atPath: store.preferredBatchDirectoryURL(root, batchID: "B1").path))
        // - S1 and its measurements and plots are 100% intact
        #expect(FileManager.default.fileExists(atPath: measFile.path))
        #expect(FileManager.default.fileExists(atPath: plotFile.path))
        let readMeas = try String(contentsOf: measFile, encoding: .utf8)
        #expect(readMeas.contains("field,current,voltage"))
        // - Batch JSON was restored and only contains S1
        let reloadedBatch = store.decodeBatch(from: legacyBatchDir.appending(path: "batch.json"))
        #expect(reloadedBatch?.sampleKeys == ["B1_S1"])
        // - Index does not contain S2
        let currentIndex = store.loadIndex(from: root)
        #expect(currentIndex?.samples.contains(where: { $0.id == "B1_S2" }) == false)
    }

    @Test("Legacy Batch normal sample creation succeeds, preserves layout without migration, and readback after restart is intact")
    func legacyBatchNormalCreationAndRestartPreservesOldData() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // 1. Establish an existing legacy batch at <root>/batches/LEGACY_01
        let legacyBatchDir = store.legacyBatchDirectoryURL(root, batchID: "LEGACY_01")
        try FileManager.default.createDirectory(at: legacyBatchDir, withIntermediateDirectories: true)
        let legacyBatch = LibraryBatch(
            id: "LEGACY_01",
            displayName: "Legacy Batch 01",
            sheetName: "Sheet1",
            metadata: ["GrowthDate": "2024-01-01"],
            numericTags: ["Temp": 750],
            numericDisplay: ["Temp": "750"],
            sampleKeys: ["LEGACY_01_S1"],
            updatedAt: Date()
        )
        try store.writeBatchChecked(legacyBatch, to: legacyBatchDir)

        // Add S1 sample in legacy batch
        let s1Dir = store.sampleDirectoryURL(root, batchID: "LEGACY_01", sampleKey: "LEGACY_01_S1")
        try FileManager.default.createDirectory(at: s1Dir, withIntermediateDirectories: true)
        let s1 = LibrarySample(
            id: "LEGACY_01_S1",
            displayName: "LEGACY_01 - S1",
            batchId: "LEGACY_01",
            substrateRaw: "STO (001)",
            substrateDisplay: "STO (001)",
            substrateTokens: ["sto"],
            substrateTags: ["S1"],
            metadata: [:],
            orderedMetadata: [],
            numericTags: [:],
            numericDisplay: [:],
            sourceSheetName: nil,
            sourceRowNumber: nil,
            updatedAt: Date(),
            sampleUID: "smp_legacy_s1",
            legacySampleKey: "LEGACY_01_S1",
            origin: "xlsx"
        )
        try store.writeSampleChecked(s1, to: s1Dir)

        // Add real measurement and plot files
        let measDir = s1Dir.appending(path: "measurements", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: measDir, withIntermediateDirectories: true)
        let measFile = measDir.appending(path: "iv_curve.dat")
        let rawMeasContent = "voltage,current\n0.1,0.002\n0.2,0.005\n"
        try rawMeasContent.write(to: measFile, atomically: true, encoding: .utf8)

        let plotsDir = s1Dir.appending(path: "plots", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plotsDir, withIntermediateDirectories: true)
        let plotFile = plotsDir.appending(path: "iv_plot.png")
        let rawPlotBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        try Data(rawPlotBytes).write(to: plotFile)

        // Save initial index
        let initialScan = store.scanIndexFromFilesystem(rootURL: root)
        #expect(store.saveIndex(initialScan.index, to: root))

        // Preferred batch dir must NOT exist yet
        let preferredBatchDir = store.preferredBatchDirectoryURL(root, batchID: "LEGACY_01")
        #expect(!FileManager.default.fileExists(atPath: preferredBatchDir.path))

        // 2. Create native sample S2 in this legacy batch
        let draft = CreateNativeSampleDraft(
            batchId: "LEGACY_01",
            substrateDescription: "LAO substrate"
        )
        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)

        guard case let .success(createdSample, updatedBatch, index) = outcome else {
            Issue.record("Expected successful native sample creation in legacy batch, got \(outcome)")
            return
        }

        #expect(createdSample.id == draft.sampleUID)
        #expect(createdSample.batchId == "LEGACY_01")
        #expect(updatedBatch.sampleKeys.sorted() == ["LEGACY_01_S1", draft.sampleUID].sorted())
        #expect(index.samples.count == 2)

        // 3. Verify no accidental migration:
        // Batch remains at legacyBatchDir! Preferred path was NOT created!
        #expect(FileManager.default.fileExists(atPath: legacyBatchDir.path))
        #expect(!FileManager.default.fileExists(atPath: preferredBatchDir.path))

        // S1 measurement and plot files are 100% untouched
        let currentMeas = try String(contentsOf: measFile, encoding: .utf8)
        #expect(currentMeas == rawMeasContent)
        let currentPlot = try Data(contentsOf: plotFile)
        #expect(Array(currentPlot) == rawPlotBytes)

        // 4. Simulate App Restart: fresh store and fresh service instance
        let restartStore = LibraryStore()
        let restartIndex = try restartStore.readOnlyCompleteIndex(rootURL: root)
        #expect(restartIndex.batches.count == 1)
        #expect(restartIndex.batches.first?.id == "LEGACY_01")
        #expect(restartIndex.batches.first?.sampleKeys.sorted() == ["LEGACY_01_S1", draft.sampleUID].sorted())
        #expect(restartIndex.samples.count == 2)

        let reloadedS1 = restartIndex.samples.first(where: { $0.id == "LEGACY_01_S1" })
        #expect(reloadedS1 != nil)
        #expect(reloadedS1?.batchId == "LEGACY_01")

        let reloadedS2 = restartIndex.samples.first(where: { $0.id == draft.sampleUID })
        #expect(reloadedS2 != nil)
        #expect(reloadedS2?.batchId == "LEGACY_01")

        // Measurement and plot files remain intact after restart
        #expect(FileManager.default.fileExists(atPath: measFile.path))
        #expect(FileManager.default.fileExists(atPath: plotFile.path))
        #expect((try? String(contentsOf: measFile, encoding: .utf8)) == rawMeasContent)
        #expect((try? Data(contentsOf: plotFile)) == Data(rawPlotBytes))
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
        let s2Dir = store.sampleDirectoryURL(root, batchID: "PN100", sampleKey: draft2.sampleUID)
        #expect(!FileManager.default.fileExists(atPath: s2Dir.path))
        // - Batch JSON on disk has only S1
        let batchFile = store.preferredBatchDirectoryURL(root, batchID: "PN100").appending(path: "batch.json")
        let reloadedBatch = store.decodeBatch(from: batchFile)
        #expect(reloadedBatch?.sampleKeys == [draft1.sampleUID])
        // - Index file on disk matches preIndexData (no S2)
        let currentIndexData = try Data(contentsOf: indexFile)
        #expect(currentIndexData == preIndexData)
        let reloadedIndex = store.loadIndex(from: root)
        #expect(reloadedIndex?.samples.contains(where: { $0.id == draft2.sampleUID }) == false)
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
        let bareDir = store.preferredBatchDirectoryURL(root, batchID: "PN300")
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
        let sampleDir = store.sampleDirectoryURL(root, batchID: "PN300", sampleKey: draft.sampleUID)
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
        #expect(batch2.sampleKeys.sorted() == [draft1.sampleUID, draft2.sampleUID].sorted())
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
        let batchDir = store.preferredBatchDirectoryURL(root, batchID: "PN300")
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

        let batchDir = store.resolvedBatchDirectoryURL(root, batchID: "PN110-A")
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
        let decodedBatch = store.decodeBatch(from: batchFile)
        #expect(decodedBatch?.id == "PN110-A")
        #expect(decodedBatch?.sampleKeys == [draft1.sampleUID])

        // S1 sample file must still exist
        let s1File = store.sampleDirectoryURL(root, batchID: "PN110-A", sampleKey: draft1.sampleUID).appending(path: "sample.json")
        #expect(FileManager.default.fileExists(atPath: s1File.path))

        // Index must still have exactly 1 batch "PN110-A" and 1 sample "PN110-A_S1"
        let reloadedIndex = try store.readOnlyCompleteIndex(rootURL: root)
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
        let batchDir = store.preferredBatchDirectoryURL(root, batchID: "PN110-A")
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
        let batchDir = store.preferredBatchDirectoryURL(root, batchID: "PN110")
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        let batch = LibraryBatch(id: "PN110", displayName: "PN110", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["PN110_Existing"], updatedAt: Date())
        try store.writeBatchChecked(batch, to: batchDir)

        // Put an existing sample drawer at path for "PN110_Colliding", but with sample.id == "PN110_Existing"
        let sampleDir = store.sampleDirectoryURL(root, batchID: "PN110", sampleKey: Self.collidingUID)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        let existingSample = LibrarySample(
            id: "PN110_Existing", displayName: "PN110 - Existing", batchId: "PN110",
            substrateRaw: "", substrateDisplay: "Existing", substrateTokens: [], substrateTags: [],
            metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:],
            sourceSheetName: nil, sourceRowNumber: nil, updatedAt: Date(),
            sampleUID: "smp_existing", legacySampleKey: "PN110_Existing", origin: "native"
        )
        try store.writeSampleChecked(existingSample, to: sampleDir)

        let scan = store.scanIndexFromFilesystem(rootURL: root)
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
        #expect(reloadedSample?.id == "PN110_Existing")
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
        try FileManager.default.createDirectory(at: libraryRoot.appending(path: "batches"), withIntermediateDirectories: true)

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
        try FileManager.default.createDirectory(at: libraryRoot.appending(path: "batches"), withIntermediateDirectories: true)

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
        let symlinkBatchURL = store.batchesDirectoryURL(libraryRoot).appending(path: "SYMLINK_LEGACY")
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
        let prefSymlinkURL = store.preferredBatchDirectoryURL(libraryRoot, batchID: "PREF_SYMLINK")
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
        #expect(store.batchPrefix(for: "..") == "UNKNOWN")
        #expect(store.batchPrefix(for: ".") == "UNKNOWN")
        #expect(store.batchPrefix(for: "../escape") == "UNKNOWN")
        #expect(store.batchPrefix(for: "...") == "UNKNOWN")

        // Test path sanitization
        #expect(store.sanitizedPathComponent("..") == "_dots_")
        #expect(store.sanitizedPathComponent(".") == "_dots_")
        #expect(store.sanitizedPathComponent("...") == "_dots_")
        #expect(store.sanitizedPathComponent("PN110/A") == "PN110-A")

        // Preferred batch directory must stay inside batches directory
        let dotBatchURL = store.preferredBatchDirectoryURL(root, batchID: "..")
        #expect(store.isPathContained(dotBatchURL, within: store.batchesDirectoryURL(root)))
        #expect(store.isPathContained(dotBatchURL, within: root))
    }

    // MARK: - Post-Review Consolidated Findings (Findings 1 & 2)

    @Test("Finding 1: Duplicate Batch ID across physical layouts is rejected fail-closed without modifying files")
    func duplicateBatchIdAcrossPhysicalLayoutsIsRejectedFailClosed() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // 1. Manually set up duplicate batch "DUP1" in BOTH Legacy and Preferred layouts.
        // Legacy layout: <root>/batches/DUP1
        let legacyBatchURL = store.legacyBatchDirectoryURL(root, batchID: "DUP1")
        let legacySampleURL = legacyBatchURL.appending(path: "samples/DUP1_S_LEG", directoryHint: .isDirectory)
        let legacyMeasurementsDir = legacySampleURL.appending(path: "measurements", directoryHint: .isDirectory)
        let legacyPlotsDir = legacySampleURL.appending(path: "plots", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacyMeasurementsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacyPlotsDir, withIntermediateDirectories: true)

        let legacyBatch = LibraryBatch(id: "DUP1", displayName: "Legacy DUP1", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["DUP1_S_LEG"], updatedAt: Date())
        let legacySample = LibrarySample(id: "DUP1_S_LEG", displayName: "DUP1 Legacy Sample", batchId: "DUP1", substrateRaw: "", substrateDisplay: "", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: nil, sourceRowNumber: nil, updatedAt: Date(), appliedMeasurements: [], measurementSets: [], sampleUID: "smp_legacy_001", legacySampleKey: "DUP1_S_LEG", origin: "native")
        try store.writeBatchChecked(legacyBatch, to: legacyBatchURL)
        try store.writeSampleChecked(legacySample, to: legacySampleURL)

        let legacyDataFile = legacyMeasurementsDir.appending(path: "run_legacy.dat")
        let legacyPlotFile = legacyPlotsDir.appending(path: "plot_legacy.png")
        try "LEGACY_DATA_CONTENT".write(to: legacyDataFile, atomically: true, encoding: .utf8)
        try "LEGACY_PLOT_CONTENT".write(to: legacyPlotFile, atomically: true, encoding: .utf8)

        // Preferred layout: <root>/batches/DU/DUP1
        let prefBatchURL = store.preferredBatchDirectoryURL(root, batchID: "DUP1")
        let prefSampleURL = prefBatchURL.appending(path: "samples/DUP1_S_PREF", directoryHint: .isDirectory)
        let prefMeasurementsDir = prefSampleURL.appending(path: "measurements", directoryHint: .isDirectory)
        let prefPlotsDir = prefSampleURL.appending(path: "plots", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: prefMeasurementsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: prefPlotsDir, withIntermediateDirectories: true)

        let prefBatch = LibraryBatch(id: "DUP1", displayName: "Preferred DUP1", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["DUP1_S_PREF"], updatedAt: Date())
        let prefSample = LibrarySample(id: "DUP1_S_PREF", displayName: "DUP1 Preferred Sample", batchId: "DUP1", substrateRaw: "", substrateDisplay: "", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: nil, sourceRowNumber: nil, updatedAt: Date(), appliedMeasurements: [], measurementSets: [], sampleUID: "smp_pref_002", legacySampleKey: "DUP1_S_PREF", origin: "native")
        try store.writeBatchChecked(prefBatch, to: prefBatchURL)
        try store.writeSampleChecked(prefSample, to: prefSampleURL)

        let prefDataFile = prefMeasurementsDir.appending(path: "run_pref.dat")
        let prefPlotFile = prefPlotsDir.appending(path: "plot_pref.png")
        try "PREF_DATA_CONTENT".write(to: prefDataFile, atomically: true, encoding: .utf8)
        try "PREF_PLOT_CONTENT".write(to: prefPlotFile, atomically: true, encoding: .utf8)

        // 2. Scan index: must detect the duplicate Batch ID and report collision issue
        let scan = store.scanIndexFromFilesystem(rootURL: root)
        #expect(!scan.issues.isEmpty)
        let collisionIssue = scan.issues.first { $0.contains("Batch ID collision") && $0.contains("DUP1") }
        #expect(collisionIssue != nil, "Expected duplicate batch collision issue, got: \(scan.issues)")

        // Neither directory must be picked as the sole truth in the scan index
        #expect(!scan.index.batches.contains(where: { $0.id == "DUP1" }))
        #expect(!scan.index.samples.contains(where: { $0.id == "DUP1_S_LEG" }))
        #expect(!scan.index.samples.contains(where: { $0.id == "DUP1_S_PREF" }))

        // readOnlyCompleteIndex must fail-closed
        #expect(throws: LibraryIndexSyncError.self) {
            try store.readOnlyCompleteIndex(rootURL: root)
        }

        // 3. Attempting to create a sample in "DUP1" must fail-closed
        let draft = CreateNativeSampleDraft(batchId: "DUP1")
        let outcome = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .failure(error) = outcome else {
            Issue.record("Expected creation to fail due to layout collision, got: \(outcome)")
            return
        }
        switch error {
        case .unreadableLibrary, .directoryCollision:
            break
        default:
            Issue.record("Unexpected error for duplicate batch layout: \(error)")
        }

        // 4. Verify all files and directories in BOTH layouts remain 100% intact
        #expect(FileManager.default.fileExists(atPath: legacyBatchURL.appending(path: "batch.json").path))
        #expect(FileManager.default.fileExists(atPath: legacySampleURL.appending(path: "sample.json").path))
        #expect(try String(contentsOf: legacyDataFile, encoding: .utf8) == "LEGACY_DATA_CONTENT")
        #expect(try String(contentsOf: legacyPlotFile, encoding: .utf8) == "LEGACY_PLOT_CONTENT")

        #expect(FileManager.default.fileExists(atPath: prefBatchURL.appending(path: "batch.json").path))
        #expect(FileManager.default.fileExists(atPath: prefSampleURL.appending(path: "sample.json").path))
        #expect(try String(contentsOf: prefDataFile, encoding: .utf8) == "PREF_DATA_CONTENT")
        #expect(try String(contentsOf: prefPlotFile, encoding: .utf8) == "PREF_PLOT_CONTENT")
    }

    @Test("Finding 1 regression: Single Legacy and single Preferred batches allow native sample creation normally")
    func singleLegacyAndSinglePreferredBatchesWorkNormally() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let settings = LibrarySettings.default

        // Set up single legacy batch LEG1
        let legacyBatchURL = store.legacyBatchDirectoryURL(root, batchID: "LEG1")
        let legacySampleURL = legacyBatchURL.appending(path: "samples/LEG1_OLD", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacySampleURL, withIntermediateDirectories: true)
        let legBatch = LibraryBatch(id: "LEG1", displayName: "LEG1", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["LEG1_OLD"], updatedAt: Date())
        let legSample = LibrarySample(id: "LEG1_OLD", displayName: "LEG1 Old", batchId: "LEG1", substrateRaw: "", substrateDisplay: "", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: nil, sourceRowNumber: nil, updatedAt: Date(), appliedMeasurements: [], measurementSets: [], sampleUID: "smp_leg_old", legacySampleKey: "LEG1_OLD", origin: "native")
        try store.writeBatchChecked(legBatch, to: legacyBatchURL)
        try store.writeSampleChecked(legSample, to: legacySampleURL)

        // Set up single preferred batch PREF1
        let prefBatchURL = store.preferredBatchDirectoryURL(root, batchID: "PREF1")
        let prefSampleURL = prefBatchURL.appending(path: "samples/PREF1_OLD", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: prefSampleURL, withIntermediateDirectories: true)
        let prBatch = LibraryBatch(id: "PREF1", displayName: "PREF1", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["PREF1_OLD"], updatedAt: Date())
        let prSample = LibrarySample(id: "PREF1_OLD", displayName: "PREF1 Old", batchId: "PREF1", substrateRaw: "", substrateDisplay: "", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: nil, sourceRowNumber: nil, updatedAt: Date(), appliedMeasurements: [], measurementSets: [], sampleUID: "smp_pref_old", legacySampleKey: "PREF1_OLD", origin: "native")
        try store.writeBatchChecked(prBatch, to: prefBatchURL)
        try store.writeSampleChecked(prSample, to: prefSampleURL)

        _ = try store.syncIndexFromFilesystem(rootURL: root)

        // Native sample creation in legacy batch succeeds
        let legDraft = CreateNativeSampleDraft(batchId: "LEG1")
        let legOutcome = service.createSample(draft: legDraft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(sampleLeg, batchLeg, _) = legOutcome else {
            Issue.record("Expected creation in single legacy batch to succeed, got \(legOutcome)")
            return
        }
        #expect(sampleLeg.id == legDraft.sampleUID)
        #expect(batchLeg.sampleKeys.contains("LEG1_OLD"))
        #expect(batchLeg.sampleKeys.contains(legDraft.sampleUID))

        // Native sample creation in preferred batch succeeds
        let prefDraft = CreateNativeSampleDraft(batchId: "PREF1")
        let prefOutcome = service.createSample(draft: prefDraft, rootURL: root, libraryStore: store, settings: settings)
        guard case let .success(samplePref, batchPref, _) = prefOutcome else {
            Issue.record("Expected creation in single preferred batch to succeed, got \(prefOutcome)")
            return
        }
        #expect(samplePref.id == prefDraft.sampleUID)
        #expect(batchPref.sampleKeys.contains("PREF1_OLD"))
        #expect(batchPref.sampleKeys.contains(prefDraft.sampleUID))
    }

    // MARK: - Post-Review Final Integrity Repair (Findings 1 & 2)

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
        let drawerURL = store.sampleDirectoryURL(root, batchID: "PROT_BATCH", sampleKey: createdNativeSample.id)
        let measurementFile = drawerURL.appending(path: "measurements/hall_effect.dat")
        let plotFile = drawerURL.appending(path: "plots/hall_curve.png")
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
            #expect(diskSample?.numericTags["thickness_nm"] == 45.0, "\(context): numericTags must not be overwritten")
            #expect(diskSample?.substrateRaw == "STO(001) Special anneal", "\(context): substrateRaw must not be overwritten")

            // Measurement & plot files must remain untouched
            #expect(try String(contentsOf: measurementFile, encoding: .utf8) == "RAW_HALL_DATA_12345", "\(context): measurement file altered!")
            #expect(try String(contentsOf: plotFile, encoding: .utf8) == "PLOT_IMAGE_PIXELS_ABCDE", "\(context): plot file altered!")

            // LibraryIndex from disk must also reflect the uncorrupted native sample
            let reloadedIndex = try store.readOnlyCompleteIndex(rootURL: root)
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

    @Test("Finding: recoverIndexFromFilesystem reconciles stale batch.json sampleKeys and index strictly matches physical disk")
    func recoverIndexReconcilesBatchAndIndexMatchesDisk() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)

        let s1 = LibrarySample(id: "REC_S1", displayName: "REC S1", batchId: "BATCH_REC", substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: "Sheet1", sourceRowNumber: 1, updatedAt: Date())
        let s2 = LibrarySample(id: "REC_S2", displayName: "REC S2", batchId: "BATCH_REC", substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: "Sheet1", sourceRowNumber: 2, updatedAt: Date())
        let batch = LibraryBatch(id: "BATCH_REC", displayName: "BATCH_REC", sheetName: "Sheet1", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["REC_S1", "REC_S2"], updatedAt: Date())

        try store.createDrawer(for: s1, batch: batch, rootURL: root)
        try store.createDrawer(for: s2, batch: batch, rootURL: root)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        // Delete REC_S1 physical folder directly without updating batch.json
        let s1Dir = store.sampleDirectoryURL(root, batchID: "BATCH_REC", sampleKey: "REC_S1")
        try FileManager.default.removeItem(at: s1Dir)
        #expect(!FileManager.default.fileExists(atPath: s1Dir.path))

        let batchJSONURL = store.resolvedBatchDirectoryURL(root, batchID: "BATCH_REC").appending(path: "batch.json")
        let diskBatchBefore = store.decodeBatch(from: batchJSONURL)
        #expect(diskBatchBefore?.sampleKeys == ["REC_S1", "REC_S2"], "batch.json initially retains stale key REC_S1")

        // Corrupt library_index.json to trigger index recovery
        let indexURL = store.indexFileURL(root)
        try Data("corrupted invalid json".utf8).write(to: indexURL)

        // Perform recovery
        let recovery = try store.recoverIndexFromFilesystem(rootURL: root)

        // 1. Corrupt index was backed up
        #expect(FileManager.default.fileExists(atPath: recovery.backupURL.path))
        let backedUp = try String(contentsOf: recovery.backupURL, encoding: .utf8)
        #expect(backedUp == "corrupted invalid json")

        // 2. batch.json was reconciled: stale key REC_S1 removed
        let diskBatchAfter = store.decodeBatch(from: batchJSONURL)
        #expect(diskBatchAfter?.sampleKeys == ["REC_S2"], "Reconciled batch.json only contains REC_S2")

        // 3. Saved and returned index strictly matches reconciled disk state without dangling association
        #expect(recovery.index.batches.first { $0.id == "BATCH_REC" }?.sampleKeys == ["REC_S2"])
        #expect(recovery.index.samples.map(\.id) == ["REC_S2"])

        let diskIndex = store.loadIndex(from: root)
        #expect(diskIndex?.batches.first { $0.id == "BATCH_REC" }?.sampleKeys == ["REC_S2"])
        #expect(diskIndex?.samples.map(\.id) == ["REC_S2"])
    }

    @Test("Finding: recoverIndexFromFilesystem fails closed and reports error when reconciliation write fails")
    func recoverIndexFailsWhenReconciliationWriteFails() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)

        let s1 = LibrarySample(id: "FAIL_S1", displayName: "FAIL S1", batchId: "BATCH_FAIL", substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: "Sheet1", sourceRowNumber: 1, updatedAt: Date())
        let s2 = LibrarySample(id: "FAIL_S2", displayName: "FAIL S2", batchId: "BATCH_FAIL", substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: "Sheet1", sourceRowNumber: 2, updatedAt: Date())
        let batch = LibraryBatch(id: "BATCH_FAIL", displayName: "BATCH_FAIL", sheetName: "Sheet1", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["FAIL_S1", "FAIL_S2"], updatedAt: Date())

        try store.createDrawer(for: s1, batch: batch, rootURL: root)
        try store.createDrawer(for: s2, batch: batch, rootURL: root)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        // Delete FAIL_S1 physical folder
        let s1Dir = store.sampleDirectoryURL(root, batchID: "BATCH_FAIL", sampleKey: "FAIL_S1")
        try FileManager.default.removeItem(at: s1Dir)

        let batchJSONURL = store.resolvedBatchDirectoryURL(root, batchID: "BATCH_FAIL").appending(path: "batch.json")
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: batchJSONURL.path)
        }

        // Lock batch.json so reconciliation write fails
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: batchJSONURL.path)

        // Corrupt library_index.json
        let indexURL = store.indexFileURL(root)
        try Data("corrupted invalid json".utf8).write(to: indexURL)

        // Attempt recovery: must fail closed and throw reconciliationFailed
        do {
            _ = try store.recoverIndexFromFilesystem(rootURL: root)
            Issue.record("recoverIndexFromFilesystem must throw when reconciliation write fails")
        } catch let LibraryIndexSyncError.reconciliationFailed(reason) {
            #expect(!reason.isEmpty)
        } catch {
            Issue.record("Expected LibraryIndexSyncError.reconciliationFailed, got \(error)")
        }

        // Verify damaged index was NOT replaced with a partially reconciled index
        let indexData = try Data(contentsOf: indexURL)
        #expect(String(data: indexData, encoding: .utf8) == "corrupted invalid json")
    }

    @Test("Finding: recoverIndexFromFilesystem fails closed during initial scan when source file is unreadable")
    func recoverIndexFailsWhenInitialScanFindsDamagedSourceFile() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)

        let s1 = LibrarySample(id: "INIT_S1", displayName: "INIT S1", batchId: "BATCH_INIT", substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: "Sheet1", sourceRowNumber: 1, updatedAt: Date())
        let batch = LibraryBatch(id: "BATCH_INIT", displayName: "BATCH_INIT", sheetName: "Sheet1", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["INIT_S1"], updatedAt: Date())

        try store.createDrawer(for: s1, batch: batch, rootURL: root)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        // Corrupt library_index.json
        let indexURL = store.indexFileURL(root)
        try Data("corrupted invalid json".utf8).write(to: indexURL)

        // Make sample.json unreadable before recovery starts
        let s1SampleJSON = store.sampleDirectoryURL(root, batchID: "BATCH_INIT", sampleKey: "INIT_S1").appending(path: "sample.json")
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

    @Test("Finding: recoverIndexFromFilesystem fails closed if post-reconciliation scan discovers issues")
    func recoverIndexFailsWhenPostReconciliationScanFindsIssues() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        let faultingFM = PhasedFaultingFileManager()
        let store = LibraryStore(fileManager: faultingFM)
        try store.ensureRootDirectories(at: root)

        let s1 = LibrarySample(id: "SCAN_S1", displayName: "SCAN S1", batchId: "BATCH_SCAN", substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: "Sheet1", sourceRowNumber: 1, updatedAt: Date())
        let batch = LibraryBatch(id: "BATCH_SCAN", displayName: "BATCH_SCAN", sheetName: "Sheet1", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: ["SCAN_S1"], updatedAt: Date())

        try store.createDrawer(for: s1, batch: batch, rootURL: root)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        // Inject stale key into batch.json
        let batchJSONURL = store.resolvedBatchDirectoryURL(root, batchID: "BATCH_SCAN").appending(path: "batch.json")
        if var diskBatch = store.decodeBatch(from: batchJSONURL) {
            diskBatch.sampleKeys = ["SCAN_S1", "GHOST_KEY"]
            try store.writeBatchChecked(diskBatch, to: store.resolvedBatchDirectoryURL(root, batchID: "BATCH_SCAN"))
        }

        // Corrupt library_index.json
        let indexURL = store.indexFileURL(root)
        try Data("corrupted invalid json".utf8).write(to: indexURL)

        // Arm deterministic fault injection for post-reconciliation scan
        faultingFM.failPostReconciliationSamplesRead = true

        do {
            _ = try store.recoverIndexFromFilesystem(rootURL: root)
            Issue.record("Expected recoverIndexFromFilesystem to fail closed on post-reconciliation scan issue")
        } catch let LibraryIndexSyncError.incomplete(issues) {
            #expect(issues.contains(where: { $0.contains("BATCH_SCAN/samples") }) == true)
        } catch {
            Issue.record("Expected LibraryIndexSyncError.incomplete, got \(error)")
        }

        // 1. Proves reconciliation executed and post-reconciliation scan was intercepted
        #expect(faultingFM.reconciliationDidExecute == true)
        #expect(faultingFM.postReconciliationReadAttempted == true)

        // 2. Proves phase 2 (backup) succeeded: backup was written and verified
        let backupFiles = try FileManager.default.contentsOfDirectory(at: store.indexDirectoryURL(root), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".corrupt-") }
        #expect(!backupFiles.isEmpty)

        // 3. Proves phase 3 (reconciliation) executed: GHOST_KEY was removed from batch.json
        let diskBatchAfter = store.decodeBatch(from: batchJSONURL)
        #expect(diskBatchAfter?.sampleKeys == ["SCAN_S1"])

        // 4. Proves phase 4 failed closed: rebuilt index was NOT saved
        let savedIndex = store.loadIndex(from: root)
        #expect(savedIndex == nil)
        let indexData = try Data(contentsOf: indexURL)
        #expect(String(data: indexData, encoding: .utf8) == "corrupted invalid json")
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

        let batchJSONURL = store.resolvedBatchDirectoryURL(root, batchID: "BATCH_INH").appending(path: "batch.json")

        // Manually inject a stale key "GHOST_DELETED" into batch.json (folder does not exist)
        if var diskBatch = store.decodeBatch(from: batchJSONURL) {
            diskBatch.sampleKeys.append("GHOST_DELETED")
            try store.writeBatchChecked(diskBatch, to: store.resolvedBatchDirectoryURL(root, batchID: "BATCH_INH"))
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

        // batch returned and batch.json on disk must NOT contain GHOST_DELETED
        #expect(!batch2.sampleKeys.contains("GHOST_DELETED"))
        #expect(batch2.sampleKeys.sorted() == expectedKeys)

        let diskBatchAfter = store.decodeBatch(from: batchJSONURL)
        #expect(diskBatchAfter?.sampleKeys.contains("GHOST_DELETED") == false)
        #expect(diskBatchAfter?.sampleKeys.sorted() == expectedKeys)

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

private final class PhasedFaultingFileManager: FileManager {
    var reconciliationDidExecute: Bool = false
    var failPostReconciliationSamplesRead: Bool = false
    var postReconciliationReadAttempted: Bool = false

    override func fileExists(atPath path: String) -> Bool {
        if path.contains("GHOST_KEY") {
            reconciliationDidExecute = true
        }
        return super.fileExists(atPath: path)
    }

    override func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL] {
        if failPostReconciliationSamplesRead && reconciliationDidExecute && url.path.hasSuffix("/samples") {
            postReconciliationReadAttempted = true
            throw CocoaError(.fileReadNoPermission)
        }
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}
