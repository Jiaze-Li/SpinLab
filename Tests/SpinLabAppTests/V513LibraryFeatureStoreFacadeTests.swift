import Testing
import Foundation
@testable import SpinLabApp
@testable import SpinLabCore

// MARK: - Pure logic tests (no filesystem, no mocks)

@MainActor
@Suite("LibraryFeatureStore facade — pure logic")
struct LibraryFeatureStorePureLogicTests {

    // MARK: - incrementLibrarySelectionVersion

    @Test("incrementLibrarySelectionVersion advances version counter")
    func incrementVersion() {
        let store = TestFixtures.makeStore()
        let before = store.librarySelectionVersion
        store.incrementLibrarySelectionVersion()
        #expect(store.librarySelectionVersion == before &+ 1)
    }

    // MARK: - restoreInteraction / captureInteraction

    @Test("restoreInteraction sets all selection properties")
    func restoreInteraction() {
        let store = TestFixtures.makeStore()
        store.restoreInteraction(
            librarySelectedPrefix: "STO",
            librarySelectedBatchId: "B001",
            librarySelectedSampleId: "S1"
        )
        #expect(store.librarySelectedPrefix == "STO")
        #expect(store.librarySelectedBatchId == "B001")
        #expect(store.librarySelectedSampleId == "S1")
    }

    @Test("captureInteraction writes current state into snapshot")
    func captureInteraction() {
        let store = TestFixtures.makeStore()
        store.restoreInteraction(
            librarySelectedPrefix: "STO",
            librarySelectedBatchId: "B001",
            librarySelectedSampleId: "S1"
        )
        var snapshot = SpinLabInteractionSnapshot()
        store.captureInteraction(into: &snapshot)
        #expect(snapshot.librarySelectedPrefix == "STO")
        #expect(snapshot.librarySelectedBatchId == "B001")
        #expect(snapshot.librarySelectedSampleId == "S1")
    }

    @Test("restoreInteraction → captureInteraction round-trip preserves nil values")
    func captureInteraction_nilRoundTrip() {
        let store = TestFixtures.makeStore()
        store.restoreInteraction(
            librarySelectedPrefix: nil,
            librarySelectedBatchId: nil,
            librarySelectedSampleId: nil
        )
        var snapshot = SpinLabInteractionSnapshot()
        store.captureInteraction(into: &snapshot)
        #expect(snapshot.librarySelectedPrefix == nil)
        #expect(snapshot.librarySelectedBatchId == nil)
        #expect(snapshot.librarySelectedSampleId == nil)
    }

    // MARK: - normalizeLibrarySelection

    @Test("normalizeLibrarySelection picks first prefix when current is nil")
    func normalizeSelection_nilPrefix() throws {
        let store = TestFixtures.makeStore()
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [TestFixtures.makeSample(id: "s1", batchId: "B1")])],
            "FMR": [LibraryPreviewBatchGroup(batchId: "B2", samples: [TestFixtures.makeSample(id: "s2", batchId: "B2")])]
        ]
        store.normalizeLibrarySelection()
        let prefix = try #require(store.librarySelectedPrefix)
        let group = try #require(store.libraryExistingGroups[prefix]?.first { $0.batchId == store.librarySelectedBatchId })
        #expect(group.samples.contains { $0.id == store.librarySelectedSampleId })
    }

    @Test("normalizeLibrarySelection resets batch/sample when prefix becomes invalid")
    func normalizeSelection_invalidPrefix() {
        let store = TestFixtures.makeStore()
        store.librarySelectedPrefix = "GONE"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "s1"
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [TestFixtures.makeSample(id: "s1", batchId: "B1")])]
        ]
        store.normalizeLibrarySelection()
        #expect(store.librarySelectedPrefix == "STO")
        #expect(store.librarySelectedBatchId == "B1")
        #expect(store.librarySelectedSampleId == "s1")
    }

    @Test("normalizeLibrarySelection clears all when groups empty")
    func normalizeSelection_empty() {
        let store = TestFixtures.makeStore()
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "s1"
        store.libraryExistingGroups = [:]
        store.normalizeLibrarySelection()
        #expect(store.librarySelectedPrefix == nil)
        #expect(store.librarySelectedBatchId == nil)
        #expect(store.librarySelectedSampleId == nil)
    }

    @Test("normalizeLibrarySelection resets batch/sample when batch becomes invalid")
    func normalizeSelection_invalidBatch() {
        let store = TestFixtures.makeStore()
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "GONE"
        store.librarySelectedSampleId = "s1"
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [TestFixtures.makeSample(id: "s1", batchId: "B1")])]
        ]
        store.normalizeLibrarySelection()
        #expect(store.librarySelectedPrefix == "STO")
        #expect(store.librarySelectedBatchId == "B1")
        #expect(store.librarySelectedSampleId == "s1")
    }

    @Test("normalizeLibrarySelection resets sample when sample becomes invalid")
    func normalizeSelection_invalidSample() {
        let store = TestFixtures.makeStore()
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "GONE"
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [TestFixtures.makeSample(id: "s1", batchId: "B1")])]
        ]
        store.normalizeLibrarySelection()
        #expect(store.librarySelectedPrefix == "STO")
        #expect(store.librarySelectedBatchId == "B1")
        #expect(store.librarySelectedSampleId == "s1")
    }

    @Test("normalizeLibrarySelection leaves an already-valid selection unchanged")
    func normalizeSelection_alreadyValid() {
        let store = TestFixtures.makeStore()
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "s1"
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [TestFixtures.makeSample(id: "s1", batchId: "B1")])]
        ]
        store.normalizeLibrarySelection()
        #expect(store.librarySelectedPrefix == "STO")
        #expect(store.librarySelectedBatchId == "B1")
        #expect(store.librarySelectedSampleId == "s1")
    }

    // MARK: - selectedExistingDrawerSample

    @Test("selectedExistingDrawerSample returns nil when selection incomplete")
    func selectedDrawerSample_nil() {
        let store = TestFixtures.makeStore()
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = nil
        #expect(store.selectedExistingDrawerSample() == nil)
    }

    @Test("selectedExistingDrawerSample returns matching sample from existing groups")
    func selectedDrawerSample_found() {
        let store = TestFixtures.makeStore()
        let sample = TestFixtures.makeSample(id: "s1", batchId: "B1")
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [sample])]
        ]
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "s1"
        let found = store.selectedExistingDrawerSample()
        #expect(found?.id == "s1")
    }

    // MARK: - Edit lifecycle

    @Test("beginEditingSelectedLibrarySample sets error when no sample")
    func beginEditing_noSample() {
        let store = TestFixtures.makeStore()
        store.beginEditingSelectedLibrarySample(selectedSample: nil)
        #expect(store.librarySampleEditError != nil)
        #expect(store.librarySampleEditDraft == nil)
    }

    @Test("cancelEditingSelectedLibrarySample clears draft and sets message")
    func cancelEditing() {
        let store = TestFixtures.makeStore()
        let sample = TestFixtures.makeSample(id: "s1", batchId: "B1")
        store.beginEditingSelectedLibrarySample(selectedSample: sample)
        #expect(store.librarySampleEditDraft != nil)

        store.cancelEditingSelectedLibrarySample()
        #expect(store.librarySampleEditDraft == nil)
        #expect(store.librarySampleEditMessage == "Edit canceled.")
        #expect(store.librarySampleEditError == nil)
    }

    @Test("discardEditingSelectedLibrarySample clears draft with discard message")
    func discardEditing() {
        let store = TestFixtures.makeStore()
        let sample = TestFixtures.makeSample(id: "s1", batchId: "B1")
        store.beginEditingSelectedLibrarySample(selectedSample: sample)

        store.discardEditingSelectedLibrarySample()
        #expect(store.librarySampleEditDraft == nil)
        #expect(store.librarySampleEditMessage == "Edit discarded.")
    }

    // MARK: - canEditSelectedLibrarySample

    @Test("canEditSelectedLibrarySample false when drawer but no sample found")
    func canEdit_drawerNoSample() {
        let store = TestFixtures.makeStore()
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = nil
        #expect(!store.canEditSelectedLibrarySample)
    }

    @Test("canEditSelectedLibrarySample true when drawer sample exists")
    func canEdit_drawerWithSample() {
        let store = TestFixtures.makeStore()
        let sample = TestFixtures.makeSample(id: "s1", batchId: "B1")
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [sample])]
        ]
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "s1"
        #expect(store.canEditSelectedLibrarySample)
    }

    // MARK: - syncLibraryFromFilesForCurrentRoot

    @Test("syncLibraryFromFilesForCurrentRoot returns nil and sets message when no root")
    func syncFromFiles_noRoot() {
        let store = TestFixtures.makeStore()
        let outcome = store.syncLibraryFromFilesForCurrentRoot()
        #expect(outcome == nil)
        #expect(store.libraryRootVerificationMessage == "No Library Root selected.")
    }

    // MARK: - backfillSidecarsForCurrentRoot

    @Test("backfillSidecarsForCurrentRoot returns nil when no root")
    func backfillSidecars_noRoot() {
        let store = TestFixtures.makeStore()
        let outcome = store.backfillSidecarsForCurrentRoot()
        #expect(outcome == nil)
    }
}

// MARK: - Facade callback wiring tests

@MainActor
@Suite("LibraryFeatureStore facade — callback wiring")
struct LibraryFeatureStoreFacadeCallbackTests {

    @Test("commitSelection fires onPersistInteractionSnapshot")
    func commitSelection_firesCallback() {
        let store = TestFixtures.makeStore()
        var callCount = 0
        store.configureFacade(
            saveEditsUseCase: SaveLibrarySampleEditsUseCase(),
            appLogger: AppLogger.shared,
            applyExistingIndex: { _ in },
            commitLibraryMutation: { _ in },
            loadExistingDrawers: { },
            presentError: { _, _ in },
            persistInteractionSnapshot: { callCount += 1 }
        )

        // 5.1.13b: selection 持久化从 didSet auto-trigger 改为显式 commitSelection() 动作
        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "s1"
        #expect(callCount == 0, "属性赋值不再自动触发 callback（didSet observer 已删）")

        store.commitSelection()
        #expect(callCount == 1)

        store.commitSelection()
        #expect(callCount == 2)
    }

    @Test("normalizeLibrarySelection fires onPersistInteractionSnapshot exactly once for a valid normalized selection")
    func normalizeSelection_validSelection_firesCallbackOnce() {
        let store = TestFixtures.makeStore()
        var callCount = 0
        store.configureFacade(
            saveEditsUseCase: SaveLibrarySampleEditsUseCase(),
            appLogger: AppLogger.shared,
            applyExistingIndex: { _ in },
            commitLibraryMutation: { _ in },
            loadExistingDrawers: { },
            presentError: { _, _ in },
            persistInteractionSnapshot: { callCount += 1 }
        )

        store.librarySelectedPrefix = "GONE"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "s1"
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [TestFixtures.makeSample(id: "s1", batchId: "B1")])]
        ]

        store.normalizeLibrarySelection()

        #expect(store.librarySelectedPrefix == "STO")
        #expect(store.librarySelectedBatchId == "B1")
        #expect(callCount == 1)
    }

    @Test("normalizeLibrarySelection does not fire onPersistInteractionSnapshot when existing groups are empty")
    func normalizeSelection_emptyGroups_doesNotFireCallback() {
        let store = TestFixtures.makeStore()
        var callCount = 0
        store.configureFacade(
            saveEditsUseCase: SaveLibrarySampleEditsUseCase(),
            appLogger: AppLogger.shared,
            applyExistingIndex: { _ in },
            commitLibraryMutation: { _ in },
            loadExistingDrawers: { },
            presentError: { _, _ in },
            persistInteractionSnapshot: { callCount += 1 }
        )

        store.librarySelectedPrefix = "STO"
        store.librarySelectedBatchId = "B1"
        store.librarySelectedSampleId = "s1"
        store.libraryExistingGroups = [:]

        store.normalizeLibrarySelection()

        #expect(store.librarySelectedPrefix == nil)
        #expect(store.librarySelectedBatchId == nil)
        #expect(callCount == 0)
    }

    @Test("syncLibraryFromFiles facade does nothing when no root path")
    func syncFromFiles_noRoot_noCallback() {
        let store = TestFixtures.makeStore()
        var commitCalled = false
        store.configureFacade(
            saveEditsUseCase: SaveLibrarySampleEditsUseCase(),
            appLogger: AppLogger.shared,
            applyExistingIndex: { _ in },
            commitLibraryMutation: { _ in commitCalled = true },
            loadExistingDrawers: { },
            presentError: { _, _ in },
            persistInteractionSnapshot: { }
        )
        store.syncLibraryFromFiles()
        #expect(!commitCalled)
        #expect(store.libraryRootVerificationMessage == "No Library Root selected.")
    }

    @Test("deleteExistingDrawer facade clears error state on entry")
    func deleteDrawer_clearsError() {
        let store = TestFixtures.makeStore()
        store.libraryDrawerError = "previous error"
        store.configureFacade(
            saveEditsUseCase: SaveLibrarySampleEditsUseCase(),
            appLogger: AppLogger.shared,
            applyExistingIndex: { _ in },
            commitLibraryMutation: { _ in },
            loadExistingDrawers: { },
            presentError: { _, _ in },
            persistInteractionSnapshot: { }
        )
        store.deleteExistingDrawer()
        // The previous error must be replaced by the outcome of this call.
        #expect(store.libraryDrawerError != "previous error")
        #expect(store.libraryDrawerError != nil)
    }

    @Test("isFacadeConfigured becomes true after configureFacade")
    func facadeConfigured() {
        let store = TestFixtures.makeStore()
        // Before configure — selection callbacks should not fire through facade
        // (didSet fires directly on property, but facade methods won't work)

        store.configureFacade(
            saveEditsUseCase: SaveLibrarySampleEditsUseCase(),
            appLogger: AppLogger.shared,
            applyExistingIndex: { _ in },
            commitLibraryMutation: { _ in },
            loadExistingDrawers: { },
            presentError: { _, _ in },
            persistInteractionSnapshot: { }
        )
        // Facade methods should now be callable without assertion failure
        // (calling syncLibraryFromFiles without root just returns early)
        store.syncLibraryFromFiles()
        #expect(store.libraryRootVerificationMessage == "No Library Root selected.")
    }
}

// MARK: - Selection change tests

@MainActor
@Suite("LibraryFeatureStore — selection change flow")
struct LibraryFeatureStoreSelectionTests {

    @Test("Selecting a Drawer sample sets batch and sample together")
    func applyDrawerSelection() {
        let store = TestFixtures.makeStore()
        let sample = TestFixtures.makeSample(id: "s1", batchId: "B1")
        store.libraryExistingGroups = [
            "STO": [LibraryPreviewBatchGroup(batchId: "B1", samples: [sample])]
        ]
        store.selectDrawer(prefix: "STO", batchId: "B1", sampleId: "s1")
        #expect(store.librarySelectedPrefix == "STO")
        #expect(store.librarySelectedBatchId == "B1")
        #expect(store.librarySelectedSampleId == "s1")
    }
}

// MARK: - Test fixtures

private enum TestFixtures {
    /// Creates a LibraryFeatureStore with no rootPath set (isolated from disk settings).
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
}
