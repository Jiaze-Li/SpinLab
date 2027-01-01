import Foundation
import SpinLabDomain

@MainActor
final class InboxFacade {
    private let inboxWorkflowService: InboxWorkflowService
    private let pendingCleanupService: PendingCleanupService
    private let inboxStore: InboxFeatureStore
    private let inboxImportFilter: InboxImportFilterService
    private let importPipeline: SpinLabImportPipeline
    private let discardPlanner = InboxPageDiscardPlanner()
    private let archiveRootsByPrefix: () -> [String: URL]

    private let existingImportedOriginalPaths: () -> Set<String>
    private let existingImportedContentFingerprints: () -> Set<String>
    private let existingImportedFileNames: () -> Set<String>
    private let syncInboxWorkspaceToPendingImports: () -> Void
    private let persistInteractionSnapshotIfReady: () -> Void
    private let selectFirstImportedPendingAndFocusInbox: (UUID) -> Void
    private let refreshRoutingRuleMetadata: () -> Void
    private let readInboxWorkspace: () -> [String: InboxPendingWorkspaceState]
    private let writeInboxWorkspace: ([String: InboxPendingWorkspaceState]) -> Void
    private let recomputedParsedHints: (SpinLabDomain.PendingImport) -> SpinLabDomain.ParsedFilenameHints
    private let pendingDisplayDraft: (SpinLabDomain.PendingImport) -> PendingImportConfirmationDraft
    private let bumpAppStateRevision: () -> Void
    private let applySelected: () -> Void
    private let applyAll: () -> Void

    init(
        inboxWorkflowService: InboxWorkflowService,
        pendingCleanupService: PendingCleanupService = PendingCleanupService(),
        inboxStore: InboxFeatureStore,
        inboxImportFilter: InboxImportFilterService,
        importPipeline: SpinLabImportPipeline,
        archiveRootsByPrefix: @escaping () -> [String: URL] = { ArchiveRootSettings.urls(LibrarySettingsStore().load()) },
        existingImportedOriginalPaths: @escaping () -> Set<String>,
        existingImportedContentFingerprints: @escaping () -> Set<String>,
        existingImportedFileNames: @escaping () -> Set<String>,
        syncInboxWorkspaceToPendingImports: @escaping () -> Void,
        persistInteractionSnapshotIfReady: @escaping () -> Void,
        selectFirstImportedPendingAndFocusInbox: @escaping (UUID) -> Void,
        refreshRoutingRuleMetadata: @escaping () -> Void,
        readInboxWorkspace: @escaping () -> [String: InboxPendingWorkspaceState],
        writeInboxWorkspace: @escaping ([String: InboxPendingWorkspaceState]) -> Void,
        recomputedParsedHints: @escaping (SpinLabDomain.PendingImport) -> SpinLabDomain.ParsedFilenameHints,
        pendingDisplayDraft: @escaping (SpinLabDomain.PendingImport) -> PendingImportConfirmationDraft,
        bumpAppStateRevision: @escaping () -> Void,
        applySelected: @escaping () -> Void,
        applyAll: @escaping () -> Void
    ) {
        self.inboxWorkflowService = inboxWorkflowService
        self.pendingCleanupService = pendingCleanupService
        self.inboxStore = inboxStore
        self.inboxImportFilter = inboxImportFilter
        self.importPipeline = importPipeline
        self.archiveRootsByPrefix = archiveRootsByPrefix
        self.existingImportedOriginalPaths = existingImportedOriginalPaths
        self.existingImportedContentFingerprints = existingImportedContentFingerprints
        self.existingImportedFileNames = existingImportedFileNames
        self.syncInboxWorkspaceToPendingImports = syncInboxWorkspaceToPendingImports
        self.persistInteractionSnapshotIfReady = persistInteractionSnapshotIfReady
        self.selectFirstImportedPendingAndFocusInbox = selectFirstImportedPendingAndFocusInbox
        self.refreshRoutingRuleMetadata = refreshRoutingRuleMetadata
        self.readInboxWorkspace = readInboxWorkspace
        self.writeInboxWorkspace = writeInboxWorkspace
        self.recomputedParsedHints = recomputedParsedHints
        self.pendingDisplayDraft = pendingDisplayDraft
        self.bumpAppStateRevision = bumpAppStateRevision
        self.applySelected = applySelected
        self.applyAll = applyAll
    }

    func importFiles(from urls: [URL]) {
        let sync = syncInboxWorkspaceToPendingImports
        let persist = persistInteractionSnapshotIfReady
        let select = selectFirstImportedPendingAndFocusInbox
        // Empty measurements and stray logs are planned for discarding with the agent CLI's scan and never imported.
        var companions: [String: [String]] = [:]
        let discards = discardPlanner.plan(
            folders: urls,
            supportedExtensions: importPipeline.supportedFileExtensions,
            ignoredExtensions: importPipeline.ignoredFileExtensions,
            archiveRoots: archiveRootsByPrefix()
        ) { companions[$0] = $1 }
        inboxStore.addPendingDiscards(discards)
        let discardedPaths = discards.reduce(into: Set<String>()) { $0.formUnion($1.importPaths) }
        inboxStore.startImportFiles(
            from: urls, archiveCompanions: companions,
            inboxImportFilter: inboxImportFilter,
            importPipeline: importPipeline,
            excludedOriginalFilePaths: existingImportedOriginalPaths().union(discardedPaths),
            excludedContentFingerprints: existingImportedContentFingerprints(),
            excludedFileNames: existingImportedFileNames(),
            onCompleted: { imported in
                sync()
                persist()
                if let pendingID = imported.first?.id {
                    select(pendingID)
                }
            }
        )
    }

    func clearPendingImports() {
        pendingCleanupService.clearImports(
            inboxStore: inboxStore,
            writeInboxWorkspace: writeInboxWorkspace,
            persistInteractionSnapshotIfReady: persistInteractionSnapshotIfReady
        )
    }

    func clearSelectedPendingImport() {
        guard let removedID = inboxStore.removeSelectedPendingImport() else {
            return
        }
        var workspace = readInboxWorkspace()
        workspace.removeValue(forKey: InteractionSnapshotKeyCodec.dictionaryKey(for: removedID))
        writeInboxWorkspace(workspace)
        persistInteractionSnapshotIfReady()
        bumpAppStateRevision()
    }

    func recomputeAllPendingParsedHints() {
        refreshRoutingRuleMetadata()
        let recomputeOutcome = inboxWorkflowService.recomputeAllPendingParsedHints(
            inboxStore: inboxStore,
            existingWorkspaceByPendingID: readInboxWorkspace(),
            recomputeHints: { [recomputedParsedHints] pending in
                recomputedParsedHints(pending)
            },
            pendingDisplayDraft: { [pendingDisplayDraft] pending in
                pendingDisplayDraft(pending)
            }
        )
        writeInboxWorkspace(recomputeOutcome.workspaceByPendingID)
        persistInteractionSnapshotIfReady()
        bumpAppStateRevision()
    }

    func applySelectedPending() {
        applySelected()
    }

    func applyAllPending() {
        applyAll()
    }
}
