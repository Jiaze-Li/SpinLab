import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Edit-confirm audit events of the Inbox (specs/01, Audit and traceability).
@MainActor
@Suite("Inbox draft audit")
struct InboxDraftAuditTests {
    @Test("saving a draft records the edited values and the samples it points at")
    func saveRecordsEditedValues() throws {
        let audit = RecordingAuditLogger()
        let pending = makePending(sourcePath: "/data/PN120_001_0deg_3w/PN120_001_0deg_3w.csv")
        let libraryRoot = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)")
        let draft = makeDraft(conditions: ["temperature": "300 K", "device": "0deg"])
        let routingDraft = PendingRoutingDraft(fileSampleKey: "PN120_001", channelSampleKeyOverrides: ["ch2": "PN120_002"])

        InboxDraftAuditRecorder(auditLogger: audit).record(
            .save, pending: pending, draft: draft, routingDraft: routingDraft,
            targets: ["PN120||STO|001"], libraryRootURL: libraryRoot
        )

        #expect(audit.importEvents.count == 1)
        let logged = try #require(audit.importEvents.first)
        #expect(logged.libraryRootURL == libraryRoot)
        #expect(logged.event.action == "save_draft")
        #expect(logged.event.result == "saved")
        #expect(logged.event.sourceFileName == pending.fileName)
        #expect(logged.event.sourceFilePath == pending.sourceFilePath)
        #expect(logged.event.targetDrawers == ["PN120||STO|001"])
        #expect(logged.event.metadata == [
            "pendingID": pending.id.uuidString,
            "workflowID": "3w",
            "sampleName": "PN120_001",
            "conditions": "device=0deg; temperature=300 K",
            "fileSampleKey": "PN120_001",
            "channelSampleOverrides": "ch2=PN120_002"
        ])
        // Nothing was written next to the Library: the recorder only hands the event to the logger.
        #expect(!FileManager.default.fileExists(atPath: libraryRoot.path))
    }

    @Test("a revert is recorded as its own edit")
    func revertIsRecorded() throws {
        let audit = RecordingAuditLogger()
        let pending = makePending(sourcePath: "/data/PN120_001_0deg_3w.csv")

        InboxDraftAuditRecorder(auditLogger: audit).record(
            .revert, pending: pending, draft: makeDraft(conditions: [:]),
            routingDraft: PendingRoutingDraft(fileSampleKey: "", channelSampleKeyOverrides: [:]),
            targets: [], libraryRootURL: nil
        )

        let logged = try #require(audit.importEvents.first)
        #expect(logged.event.action == "revert_draft")
        #expect(logged.event.result == "reverted")
        #expect(logged.libraryRootURL == nil)
    }

    @Test("Save Draft in the Inbox store goes to the injected audit log with the open Library")
    func inboxStoreRecordsDraftEdit() throws {
        let audit = RecordingAuditLogger()
        let pending = makePending(sourcePath: "/data/PN120_001_0deg_3w.csv")
        let store = InboxFeatureStore(
            inboxRepository: InboxRepository(persistence: LocalPersistenceStub(
                pendingImports: [pending], archivedRecords: [], projects: [],
                interactionSnapshot: SpinLabInteractionSnapshot()
            )),
            routingCapabilities: .live,
            ruleRuntime: DefaultRuleRuntimeCapability(ruleProvider: FixedRules.bundled),
            auditLogger: audit
        )
        var draft = makeDraft(conditions: ["temperature": "300 K"])
        draft.v2Targets = [V2IngestTarget(sampleUID: "uid-pn120-001")]
        let libraryRoot = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)")

        store.recordDraftEdit(
            .save, pending: pending, draft: draft,
            routingDraft: PendingRoutingDraft(fileSampleKey: "PN120_001", channelSampleKeyOverrides: [:]),
            libraryRootURL: libraryRoot
        )

        #expect(audit.importEvents.count == 1)
        let logged = try #require(audit.importEvents.first)
        #expect(logged.event.action == "save_draft")
        #expect(logged.event.targetDrawers == ["uid-pn120-001"])
        #expect(logged.event.metadata["v2Targets"] == "uid-pn120-001")
        #expect(logged.libraryRootURL == libraryRoot)
    }

    @Test("the samples of a draft are its V2 targets when it has any, else the route's samples")
    func targetsPreferV2Targets() {
        let route = [SpinLabDomain.RouteTarget(sampleId: "PN120||STO|001", channels: ["file"])]
        var draft = makeDraft(conditions: [:])
        #expect(InboxDraftAuditRecorder.targets(draft: nil, routeTargets: route) == ["PN120||STO|001"])
        #expect(InboxDraftAuditRecorder.targets(draft: draft, routeTargets: route) == ["PN120||STO|001"])
        draft.v2Targets = [V2IngestTarget(sampleUID: "uid-a"), V2IngestTarget(sampleUID: "uid-b")]
        #expect(InboxDraftAuditRecorder.targets(draft: draft, routeTargets: route) == ["uid-a", "uid-b"])
    }

    @Test("Apply records the confirmed draft before any apply event of that file")
    func applyRecordsConfirmationFirst() async throws {
        let audit = RecordingAuditLogger()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-draft-audit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryRoot = root.appendingPathComponent("library", isDirectory: true)
        // The source file is missing, so the apply fails after the confirmation and writes nothing.
        let pending = makePending(sourcePath: root.appendingPathComponent("PN120_001_0deg_3w.csv").path)
        let target = SpinLabDomain.RouteTarget(sampleId: "PN120||STO|001", channels: ["file"])
        let draft = makeDraft(conditions: ["temperature": "300 K"])
        let routingDraft = PendingRoutingDraft(fileSampleKey: "PN120_001", channelSampleKeyOverrides: [:])
        let context = ApplyCoordinator.ApplyContext(
            pendingImports: [pending],
            routingSnapshots: [pending.id: matchedSnapshot(targets: [target])],
            libraryIndex: LibraryIndex(
                createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0),
                registryInternalPath: nil, registrySourcePath: nil, batches: [], samples: []
            ),
            libraryRootURL: libraryRoot
        )

        let outcome = await ApplyCoordinator().apply(
            scope: .selected(pending.id),
            context: context,
            libraryStore: LibraryStore(),
            applyService: InboxArchiveApplyService(auditLogger: audit),
            draftFor: { $0 == pending.id ? draft : nil },
            routingDrafts: [pending.id: routingDraft]
        )

        guard case .failure = outcome else {
            Issue.record("a missing source file must fail the apply: \(outcome)")
            return
        }
        #expect(audit.importEvents.map(\.event.action) == ["confirm_draft", "apply_import"])
        let confirmed = try #require(audit.importEvents.first)
        #expect(confirmed.libraryRootURL == libraryRoot)
        #expect(confirmed.event.result == "confirmed")
        #expect(confirmed.event.targetDrawers == ["PN120||STO|001"])
        #expect(confirmed.event.metadata["conditions"] == "temperature=300 K")
        #expect(confirmed.event.metadata["fileSampleKey"] == "PN120_001")
        #expect(audit.importEvents.last?.event.result == "failed")
    }

    @Test("an item Apply does not take is not recorded as confirmed")
    func ineligibleItemIsNotConfirmed() async {
        let audit = RecordingAuditLogger()
        let pending = makePending(sourcePath: "/data/PN120_001_0deg_3w.csv")
        let context = ApplyCoordinator.ApplyContext(
            pendingImports: [pending],
            routingSnapshots: [:],
            libraryIndex: LibraryIndex(
                createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0),
                registryInternalPath: nil, registrySourcePath: nil, batches: [], samples: []
            ),
            libraryRootURL: FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)")
        )

        let outcome = await ApplyCoordinator().apply(
            scope: .all, context: context, libraryStore: LibraryStore(),
            applyService: InboxArchiveApplyService(auditLogger: audit)
        )

        #expect(outcome == .nothingToApply)
        #expect(audit.importEvents.isEmpty)
    }

    private func makePending(sourcePath: String) -> SpinLabDomain.PendingImport {
        SpinLabDomain.PendingImport(
            fileName: URL(fileURLWithPath: sourcePath).lastPathComponent,
            sourceFilePath: sourcePath,
            parsedHints: SpinLabDomain.ParsedFilenameHints()
        )
    }

    private func makeDraft(conditions: [String: String]) -> PendingImportConfirmationDraft {
        PendingImportConfirmationDraft(
            batchName: "PN120", sampleName: "PN120_001", measurementName: "3w", workflowID: "3w",
            conditionValues: conditions, selectedExistingProjectName: PendingImportConfirmationDraft.noProjectOption,
            newProjectName: ""
        )
    }

    private func matchedSnapshot(targets: [SpinLabDomain.RouteTarget]) -> SpinLabDomain.PendingRoutingSnapshot {
        SpinLabDomain.PendingRoutingSnapshot(
            mode: .fileLevel,
            verdict: .libraryMatched,
            scopes: [],
            unresolvedScopes: [],
            conflicts: [],
            routePlan: SpinLabDomain.RoutePlan(
                planningStatus: .reviewRequired,
                targets: targets,
                channelResolutions: [],
                unresolvedChannels: [],
                conflicts: []
            )
        )
    }
}
