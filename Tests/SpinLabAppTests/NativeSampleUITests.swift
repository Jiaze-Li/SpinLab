import Foundation
import Testing
@testable import SpinLabApp

@MainActor
@Suite("Native Sample UI & Integrated Acceptance", .rulesGlobalState)
struct NativeSampleUITests {
    private func makeTempLibrary() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-native-ui-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: settingsURL(for: url))
    }

    /// Settings live next to the temp library, never in the developer's real Application Support (F002).
    private func settingsURL(for root: URL) -> URL {
        root.deletingLastPathComponent()
            .appending(path: root.lastPathComponent + "-library_settings.json")
    }

    private func makeAppState(root: URL) -> SpinLabAppState {
        SpinLabAppState(
            environment: .live(),
            rulesBookSettings: RulesBookSettings(),
            librarySettingsStore: LibrarySettingsStore(settingsURL: settingsURL(for: root))
        )
    }

    @Test("Confirming a held phone submission with no usable Library says why and keeps it waiting")
    func confirmHeldPhoneSubmissionWithoutApplier() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }
        let appState = makeAppState(root: root)
        let held = HeldPhoneSubmission(
            submissionId: "held-1",
            envelope: PhoneGrowthEnvelope(kind: .addLayer, batch: "PN1", growthType: "pld", growth: [:]),
            reason: .staleEdit(currentFingerprint: "f"))
        appState.heldPhoneSubmissions = [held]

        let problem = appState.confirmHeldPhoneSubmission(held)

        #expect(problem?.contains("Not applied") == true)
        #expect(appState.library.libraryDrawerError == problem)
        #expect(appState.heldPhoneSubmissions == [held])
    }

    private func submit(
        _ draft: CreateNativeSampleDraft, to state: SpinLabAppState, operationID: String, replayed: Bool = false
    ) throws -> LibrarySample {
        let request = FirstGrowthRequest(
            operationID: operationID, growthTypeID: "pld", fields: [GrowthRawField("material", "SRO")]
        )
        switch state.createNativeSamplesWithGrowth(drafts: [draft], growth: request, rules: .builtin) {
        case let .failure(error):
            throw error
        case let .success(result):
            #expect(result.replayed == replayed)
            #expect(result.batch.id == draft.batchId)
            #expect(result.samples.map(\.id) == [draft.sampleUID])
            return try #require(result.samples.first)
        }
    }

    // MARK: - AC1: Creation & Navigation in UI

    @Test("Create a sample via appState, auto-navigate, and browse in Sample Workspace")
    func createNativeSampleAndNavigate() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        try LibraryStore().initializeV2Library(at: root)

        let appState = makeAppState(root: root)
        appState.updateLibraryRoot(to: root)

        // A new Library starts empty
        #expect(appState.library.libraryExistingGroups.isEmpty)

        // User submits CreateNativeSampleDraft
        let draft = CreateNativeSampleDraft(
            batchId: "PN110",
            substrateDescription: "STO(001)",
            displayName: "My Native Sample"
        )
        let sample = try submit(draft, to: appState, operationID: "new-sample")
        let record = try #require(appState.loadGrowthRecord(batchID: "PN110"))
        #expect(record.growths.map(\.sampleUIDs) == [[sample.id]])
        #expect(record.growths.first?.growthTypeId == "pld")

        #expect(sample.id == sample.sampleUID)
        #expect(sample.id.hasPrefix("smp_"))
        #expect(sample.displayName == "My Native Sample")
        #expect(sample.origin == "native")
        #expect(sample.batchId == "PN110")

        // UI state assertions:
        // 1. Existing groups populated
        let existingGroups = appState.library.libraryExistingGroups["PN"]
        #expect(existingGroups != nil)
        let batchGroup = existingGroups?.first(where: { $0.batchId == "PN110" })
        #expect(batchGroup != nil)
        #expect(batchGroup?.samples.contains(where: { $0.id == sample.id }) == true)

        // 2. Navigation automatically opened the new sample drawer
        #expect(appState.library.librarySelectedPrefix == "PN")
        #expect(appState.library.librarySelectedBatchId == "PN110")
        #expect(appState.library.librarySelectedSampleId == sample.id)
        #expect(appState.library.currentRoute == .sampleWorkspace(prefix: "PN", batchId: "PN110"))

        // 3. User feedback message set
        #expect(appState.library.libraryDrawerMessage == "Created 1 sample with their growth.")
        #expect(appState.library.libraryDrawerError == nil)
    }

    // MARK: - AC2: App Restart Simulation & State Stability

    @Test("Simulate App restart: samples, identities and relationships are intact and consistent")
    func appRestartPreservesSamplesAndIdentities() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        try LibraryStore().initializeV2Library(at: root)

        var originalSampleUID: String = ""

        // Session 1: Create sample and close app
        do {
            let appState1 = makeAppState(root: root)
            appState1.updateLibraryRoot(to: root)

            let draft = CreateNativeSampleDraft(
                batchId: "PN110",
                substrateDescription: "STO(001)",
                displayName: "Persistent Sample"
            )
            let sample = try submit(draft, to: appState1, operationID: "persistent-sample")
            originalSampleUID = sample.sampleUID ?? ""
            #expect(!originalSampleUID.isEmpty)
        }

        // Session 2: Launch a new App instance pointing to the same library root
        do {
            let appState2 = makeAppState(root: root)
            appState2.updateLibraryRoot(to: root)

            let groups = appState2.library.libraryExistingGroups["PN"]
            #expect(groups != nil)
            let batchGroup = groups?.first(where: { $0.batchId == "PN110" })
            #expect(batchGroup != nil)

            let restoredSample = batchGroup?.samples.first(where: { $0.sampleUID == originalSampleUID })
            #expect(restoredSample != nil)
            #expect(restoredSample?.sampleUID == originalSampleUID)
            #expect(restoredSample?.persistentIdentity == originalSampleUID)
            #expect(restoredSample?.displayName == "Persistent Sample")
            #expect(restoredSample?.origin == "native")
            let record = try #require(appState2.loadGrowthRecord(batchID: "PN110"))
            #expect(record.growths.map(\.sampleUIDs) == [[originalSampleUID]])
        }
    }

    // MARK: - K3 / K4: identical attributes coexist; a re-submitted form creates one sample

    @Test("Identical batch and substrate create two samples; re-submitting one form creates only one")
    func identicalAttributesCoexistAndResubmitIsIdempotent() throws {
        let root = try makeTempLibrary()
        defer { cleanup(root) }

        try LibraryStore().initializeV2Library(at: root)

        let appState = makeAppState(root: root)
        appState.updateLibraryRoot(to: root)

        let draftA = CreateNativeSampleDraft(batchId: "PN110", substrateDescription: "STO(001)", displayName: "Same Name")
        let a = try submit(draftA, to: appState, operationID: "form-a")
        // Double click on the same form: both Sample and Growth retain their identities.
        let aAgain = try submit(draftA, to: appState, operationID: "form-a", replayed: true)
        #expect(aAgain.id == a.id)

        // A second form with identical attributes is a different sample.
        let draftB = CreateNativeSampleDraft(batchId: "PN110", substrateDescription: "STO(001)", displayName: "Same Name")
        let b = try submit(draftB, to: appState, operationID: "form-b")
        let record = try #require(appState.loadGrowthRecord(batchID: "PN110"))
        #expect(record.growths.map(\.sampleUIDs) == [[a.id], [b.id]])
        #expect(b.id != a.id)

        let batchGroup = appState.library.libraryExistingGroups["PN"]?.first(where: { $0.batchId == "PN110" })
        #expect(batchGroup?.samples.count == 2)
    }

    // MARK: - UI Static Structure Contract

    private func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    @Test("Verify New Sample entry points and sheet accessibility identifiers")
    func verifyUIEntryPointsAndIdentifiers() throws {
        let primarySource = try source("Sources/SpinLabApp/Library/UI/LibrarySampleWorkspacePrimaryView.swift")
        #expect(primarySource.contains("SampleWorkspace.NewSampleButton"))
        #expect(primarySource.contains("SampleWorkspace.EmptyStateCreateButton"))
        #expect(primarySource.contains("CreateNativeSampleSheetView("))

        let managementSource = try source("Sources/SpinLabApp/Library/UI/LibraryPrimaryView.swift")
        #expect(managementSource.contains("Library.NewSampleButton"))
        #expect(managementSource.contains("CreateNativeSampleSheetView("))
    }
}
