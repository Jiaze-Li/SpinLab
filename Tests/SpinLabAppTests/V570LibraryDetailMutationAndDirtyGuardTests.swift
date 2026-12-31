import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Library Detail changes only the selected Library sample: with no sample selected every Detail
/// change is a no-op (`canMutateLibraryDetailSelection`), and a dirty edit draft survives a rebuild
/// of the Library lists.
@MainActor
@Suite("V5.7.0 Library Detail Mutation Scope + Dirty-Edit Guard", .rulesGlobalState)
struct V570LibraryDetailMutationAndDirtyGuardTests {

    // MARK: - A selected sample is the target of Detail changes

    @Test("With sample B selected, Detail may change it and B is the target")
    func selectedSampleIsMutationTarget() {
        let store = TestFixtures.makeStore()
        let sample = TestFixtures.makeSample(id: "B", batchId: "B1")
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [sample])]
        ]
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "B"

        #expect(store.canMutateLibraryDetailSelection)
        #expect(store.selectedExistingDrawerSample()?.id == "B")
    }

    // Dirty draft → another sample, back to the same sample, and Save and Switch run on the
    // real navigation path: PR1LibraryNavigationTransactionTests, PR191SaveAndSwitchOutcomeTests.

    // MARK: - Deleting a measurement needs a selected sample (disk-real)

    @Test("deleteAppliedMeasurement is a no-op with no sample selected and deletes for real with one")
    func noSelection_deleteAppliedMeasurement_isNoOp_diskReal() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(
            path: "v570-detail-mutation-scope-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let sampleDir = root.appending(path: "batches/STO/B1/samples/B/measurements/AHE")
        try fm.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        let dataFileURL = sampleDir.appending(path: "run1.dat")
        try Data("measurement data".utf8).write(to: dataFileURL)
        let sidecarURL = sampleDir.appending(path: "run1.dat.spinlab.json")
        let sidecar = SpinLabFileSidecar(
            workflow: "AHE",
            workflowDisplayName: "AHE",
            channels: [],
            sourceFilePath: "/original/run1.dat",
            appliedAt: Date(),
            ruleSnapshot: SidecarRuleSnapshot(
                ruleSetVersion: 0,
                ruleSetFingerprint: "test:fixture",
                appliedAt: Date(),
                fields: SidecarRuleFields(sampleID: nil, conditions: [:], substrateTags: [])
            )
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(sidecar).write(to: sidecarURL)

        let measurement = AppliedMeasurement(
            id: sidecarURL.path,
            workflow: "AHE",
            workflowDisplayName: "AHE",
            conditions: [:],
            appliedAt: Date(),
            sourceFileName: "run1.dat"
        )

        let store = TestFixtures.makeStore()
        store.librarySettings.rootPath = root.path

        // No sample selected: the callback must not fire at all.
        store.deleteAppliedMeasurement(measurement)
        #expect(fm.fileExists(atPath: sidecarURL.path), "no sample is selected, so nothing may be deleted")
        #expect(fm.fileExists(atPath: dataFileURL.path))

        // With the sample selected, the same call deletes its measurement.
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "B"
        store.deleteAppliedMeasurement(measurement)
        #expect(!fm.fileExists(atPath: sidecarURL.path), "the selected sample's measurement must be deleted")
        #expect(!fm.fileExists(atPath: dataFileURL.path))
    }

    // MARK: - Creating a set needs a selected sample (in-memory)

    @Test("createMeasurementSet is a no-op with no sample selected")
    func noSelection_createMeasurementSet_isNoOp() {
        let store = TestFixtures.makeStore()
        let sample = TestFixtures.makeSample(id: "B", batchId: "B1")
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [sample])]
        ]
        store.librarySettings.rootPath = FileManager.default.temporaryDirectory.path
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"

        store.createMeasurementSet(name: "New Set", workflow: "AHE", initialMember: nil)

        let unchanged = store.libraryExistingGroups["STO"]?
            .first(where: { $0.batchId == "B1" })?
            .samples
            .first(where: { $0.id == "B" })
        #expect(unchanged?.measurementSets.isEmpty == true)
    }

    // MARK: - Deleting a metric record needs a selected sample (disk-real)

    @Test("deleteMetricRecord is a no-op with no sample selected and deletes for real with one")
    func noSelection_deleteMetricRecord_isNoOp_diskReal() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(
            path: "v570-detail-mutation-scope-metric-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let record = WorkbenchMetricRecord(
            recordID: UUID().uuidString,
            sampleKey: "B",
            displayKey: "B",
            workflowID: "AHE",
            metric: "Hc",
            value: 0.05,
            canonicalUnit: "T",
            conditions: [:],
            generatedAt: Date(timeIntervalSince1970: 1_712_146_400),
            runID: UUID().uuidString,
            overrideInfo: nil
        )
        var dataStore = WorkbenchMeasurementDataStore()
        dataStore.append(record)

        let dir = root.appending(path: "samples/B/_spinlab", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(dataStore).write(to: dir.appending(path: "measurement_data.json"))

        let identityKey = WorkbenchMetricIdentity.makeIdentityKey(
            sampleKey: "B", workflowID: "AHE", metric: "Hc", conditions: [:]
        )

        let store = TestFixtures.makeStore()
        store.librarySettings.rootPath = root.path

        store.deleteMetricRecord(identityKey: identityKey)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let stillThere = try decoder.decode(
            WorkbenchMeasurementDataStore.self,
            from: Data(contentsOf: dir.appending(path: "measurement_data.json"))
        )
        #expect(stillThere.records.count == 1, "no sample is selected, so nothing may be deleted")

        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "B"
        store.deleteMetricRecord(identityKey: identityKey)

        let afterDrawerDelete = try decoder.decode(
            WorkbenchMeasurementDataStore.self,
            from: Data(contentsOf: dir.appending(path: "measurement_data.json"))
        )
        #expect(afterDrawerDelete.records.isEmpty, "the selected sample's metric record must be deleted")
    }

    // MARK: - Save while no edit session exists fails and propagates the error

    /// The gate must be edit-session ownership: a call to
    /// save with no active Drawer draft must fail — and, critically, must set
    /// `librarySampleEditError` so `saveAndContinuePendingLibrarySelectionChange`
    /// can detect the failure and refuse to apply a pending selection change.
    @Test("saveLibrarySampleEdits with no active edit session fails and sets librarySampleEditError")
    func saveWithNoActiveEditSession_failsAndSetsError() {
        let store = TestFixtures.makeStore()
        store.librarySettings.rootPath = FileManager.default.temporaryDirectory.path
        store.librarySampleEditDraft = nil
        store.libraryState.sampleEditBaseSample = nil

        let outcome = store.saveLibrarySampleEdits(
            useCase: SaveLibrarySampleEditsUseCase()
        )

        guard case .failure = outcome else {
            Issue.record("Expected .failure when there is no active edit session, got \(outcome)")
            return
        }
        #expect(store.librarySampleEditError != nil, "Failure must propagate via librarySampleEditError so callers don't proceed as if it succeeded")
    }

    // MARK: - A dirty draft survives a rebuild of the Library lists

    /// Every Library write ends in `commitLibraryMutation` → `applyExistingIndex` →
    /// `reconcileLibrarySampleEditingSelection()`, which must not cancel the draft of a sample that
    /// is still selected.
    @Test("applyExistingIndex keeps the selected sample's dirty draft")
    func applyExistingIndexKeepsDirtyDraft() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(
            path: "v570-apply-existing-index-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let appState = SpinLabAppState(
            persistence: LocalPersistenceStub(),
            libraryArchiveScan: LibraryArchiveScanService(
                rootURL: fm.temporaryDirectory.appending(
                    path: "spinlab-v570-scan-\(UUID().uuidString)", directoryHint: .isDirectory
                )
            )
        )

        let batch = LibraryBatch(
            id: "B1", displayName: "B1", sheetName: "STO",
            metadata: [:], numericTags: [:], numericDisplay: [:],
            sampleKeys: ["B"], updatedAt: Date()
        )
        let sampleB = LibrarySample(
            id: "B", displayName: "B", batchId: "B1",
            substrateRaw: "", substrateDisplay: "", substrateTokens: [],
            substrateTags: ["clean"], metadata: [:], orderedMetadata: [],
            numericTags: [:], numericDisplay: [:],
            sourceSheetName: nil, sourceRowNumber: nil, updatedAt: Date()
        )
        try appState.library.libraryStore.initializeLegacyFixture(at: root)
        try appState.library.libraryStore.createDrawer(for: sampleB, batch: batch, rootURL: root)

        appState.library.librarySettings.rootPath = root.path
        appState.loadExistingDrawers()

        // buildPreviewGroups keys existing groups on the letters prefix of
        // the batch id (LibrarySort.batchSortKey), not the sheet name.
        appState.library.librarySelectedPrefix = "B"
        appState.library.librarySelectedBatchId = "B1"
        appState.library.librarySelectedSampleId = "B"

        guard let persistedB = appState.library.selectedExistingDrawerSample() else {
            Issue.record("Seeded Drawer sample B not found after loadExistingDrawers")
            return
        }
        let originalDraft = appState.library.librarySampleEditService.makeDraft(from: persistedB)
        var dirtyDraft = originalDraft
        dirtyDraft.substrateTagsText = "dirty"
        appState.library.librarySampleEditDraft = dirtyDraft
        appState.library.libraryState.sampleEditOriginalDraft = originalDraft
        appState.library.libraryState.sampleEditBaseSample = persistedB
        #expect(appState.library.librarySampleEditIsDirty)

        guard let index = appState.library.loadExistingDrawersIndexForCurrentRoot() else {
            Issue.record("Expected a rebuildable index for the seeded root")
            return
        }
        appState.applyExistingIndex(index)

        #expect(appState.library.librarySelectedSampleId == "B")
        #expect(appState.library.librarySampleEditDraft?.sampleId == "B")
        #expect(appState.library.librarySampleEditDraft?.substrateTagsText == "dirty")
        #expect(appState.library.librarySampleEditIsDirty)
    }
}

// MARK: - Test fixtures

private enum TestFixtures {
    @MainActor
    static func makeStore() -> LibraryFeatureStore {
        let store = LibraryFeatureStore()
        store.librarySettings.rootPath = nil
        return store
    }

    static func makeSample(id: String, batchId: String) -> LibrarySample {
        LibrarySample(
            id: id,
            displayName: id,
            batchId: batchId,
            substrateRaw: "",
            substrateDisplay: "",
            substrateTokens: [],
            substrateTags: [],
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            updatedAt: Date()
        )
    }

    static func makeDraft(sampleId: String, substrateTagsText: String) -> LibrarySampleEditDraft {
        LibrarySampleEditDraft(
            sampleId: sampleId,
            batchId: "B1",
            baseUpdatedAt: Date(),
            substrateTagsText: substrateTagsText,
            numericValues: [],
            metadataValues: []
        )
    }
}
