import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@MainActor
@Suite("V7.2 Inbox Workflow ID Preservation", .serialized, .rulesGlobalState)
struct V72InboxWorkflowPreservationTests {

    // MARK: - Pending draft tests (SpinLabAppState routing)

    @Test("unknown workflow ID is preserved in defaultConfirmationDraft when workflowDefinitions is empty")
    func unknownWorkflowPreservedInConfirmationDraft() {
        let pending = makePending(workflowID: "RT")
        let appState = makeAppState(pendingImports: [pending])

        let draft = appState.defaultConfirmationDraft(for: pending)

        #expect(draft.workflowID == "RT")
    }

    @Test("an unknown workflow ID survives Apply in the stored Source context")
    func unknownWorkflowPreservedInApply() throws {
        let s = try AssetTestSupport.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let url = try makeTestInputFolder("workflow-id").appending(path: "input.csv")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try Data("test\n1\n".utf8).write(to: url)
        let pending = SpinLabDomain.PendingImport(
            fileName: url.lastPathComponent, sourceFilePath: url.path,
            parsedHints: SpinLabDomain.ParsedFilenameHints(workflowID: "RT")
        )
        let draft = PendingImportConfirmationDraft(
            batchName: "", sampleName: "", measurementName: "", workflowID: "RT", conditionValues: [:],
            selectedExistingProjectName: PendingImportConfirmationDraft.noProjectOption, newProjectName: "",
            v2Targets: [V2IngestTarget(sampleUID: s.uidA)]
        )
        let result = try InboxArchiveApplyService().apply(
            pending: pending, libraryStore: s.store, libraryRootURL: s.root, draft: draft, workflowDefinitions: []
        )
        let sourceID = try #require(result.v2TargetResults.first?.sourceID)
        #expect(try s.service.sourceContext(sourceID: sourceID, rootURL: s.root)?.workflowID == "RT")
    }

    // MARK: - Helpers

    private func makePending(workflowID: String?) -> SpinLabDomain.PendingImport {
        SpinLabDomain.PendingImport(
            workflow: .amrPhe,
            fileName: "RT_1mA_ch1_PN42_wafer.dat",
            sourceFilePath: "/tmp/RT_1mA_ch1_PN42_wafer.dat",
            originalFilePath: nil,
            importedAt: .now,
            status: .needsConfirmation,
            parsedHints: SpinLabDomain.ParsedFilenameHints(workflowID: workflowID)
        )
    }

    private func makeAppState(pendingImports: [SpinLabDomain.PendingImport]) -> SpinLabAppState {
        let persistence = MockPersistenceForV72(pendingImports: pendingImports)
        return SpinLabAppState(
            persistence: persistence,
            libraryArchiveScan: LibraryArchiveScanService(
                rootURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("spinlab-v72-\(UUID().uuidString)", isDirectory: true)
            )
        )
    }

}

private final class MockPersistenceForV72: SpinLabPersistence {
    var pendingImportsValue: [SpinLabDomain.PendingImport]
    var archivedRecordsValue: [SpinLabDomain.ArchivedRecord] = []
    var projectsValue: [SpinLabDomain.Project] = []
    var interactionSnapshotValue: SpinLabInteractionSnapshot = SpinLabInteractionSnapshot()

    init(pendingImports: [SpinLabDomain.PendingImport]) {
        self.pendingImportsValue = pendingImports
    }

    func loadPendingImports() -> [SpinLabDomain.PendingImport] { pendingImportsValue }
    func savePendingImports(_ imports: [SpinLabDomain.PendingImport]) { pendingImportsValue = imports }
    func loadArchivedRecords() -> [SpinLabDomain.ArchivedRecord] { archivedRecordsValue }
    func saveArchivedRecords(_ records: [SpinLabDomain.ArchivedRecord]) { archivedRecordsValue = records }
    func loadProjects() -> [SpinLabDomain.Project] { projectsValue }
    func loadInteractionSnapshot() -> SpinLabInteractionSnapshot { interactionSnapshotValue }
    func saveInteractionSnapshot(_ snapshot: SpinLabInteractionSnapshot) { interactionSnapshotValue = snapshot }
}
