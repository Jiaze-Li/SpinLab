import Foundation
import SpinLabDomain

/// What the Inbox area needs from the running app. App implements it; Inbox never names App's types.
@MainActor
protocol InboxAppContext: AnyObject {
    var inbox: InboxFeatureStore { get }
    var applyProgressState: ApplyProgressState { get }
    var workflowDefinitions: [WorkflowDefinition] { get }
    var isV2LibraryLayout: Bool { get }
    var v2ActiveSamplesByBatch: [(batchId: String, samples: [LibrarySample])] { get }
    var selectedPendingImport: SpinLabDomain.PendingImport? { get }

    // Remembered Inbox view and per-file workspace state (kept in the app's interaction snapshot).
    func inboxViewInteractionState() -> InboxInteractionState
    func updateInboxViewInteractionState(_ state: InboxInteractionState, source: String)
    func inboxWorkspace(for pendingID: UUID) -> InboxPendingWorkspaceState?
    func updateInboxWorkspace(_ workspace: InboxPendingWorkspaceState?, for pendingID: UUID, source: String)

    func conditionLabel(for definitionID: String) -> String

    func importFiles(from urls: [URL])
    func clearPendingImports()
    func clearSelectedPendingImport()
    func recomputeAllPendingParsedHints()
    func refreshPendingDrawerMatches(for pendingIDs: [UUID]?)
    func applySelectedPendingImport()
    func applyAllPendingImports()
    func hasAnyAllGoodPendingImports() -> Bool
    func hasAnyV2ReadyPendingImports() -> Bool
    func canMoveOutOfQueue(pendingID: UUID) -> Bool
    func moveOutOfQueue(pendingID: UUID)

    func pendingDisplayDraft(for pending: SpinLabDomain.PendingImport) -> PendingImportConfirmationDraft
    func pendingDisplayWarningItems(for pending: SpinLabDomain.PendingImport) -> [PendingDisplayWarning]
    func pendingMissingRequiredTagLabels(
        for pending: SpinLabDomain.PendingImport, draftOverride: PendingImportConfirmationDraft?
    ) -> [String]
    func pendingRoutePresentation(for pending: SpinLabDomain.PendingImport) -> PendingRoutePresentation
    func pendingRoutePresentation(
        for pending: SpinLabDomain.PendingImport, routingDraft: PendingRoutingDraft, sampleName: String
    ) -> PendingRoutePresentation
    func pendingRoutePresentationByID() -> [UUID: PendingRoutePresentation]
    func pendingRoutingSnapshot(for pending: SpinLabDomain.PendingImport) -> SpinLabDomain.PendingRoutingSnapshot
    func pendingRoutingPreviewSnapshot(
        for pending: SpinLabDomain.PendingImport, routingDraft: PendingRoutingDraft, sampleName: String
    ) -> SpinLabDomain.PendingRoutingSnapshot
    func routingDraft(for pending: SpinLabDomain.PendingImport) -> PendingRoutingDraft
    func routingDraftBaseline(for pending: SpinLabDomain.PendingImport) -> PendingRoutingDraft
    func isRoutingDraftDirty(_ draft: PendingRoutingDraft, for pending: SpinLabDomain.PendingImport) -> Bool
    func hasSavedRoutingDraft(for pending: SpinLabDomain.PendingImport) -> Bool
    func saveRoutingDraft(_ draft: PendingRoutingDraft, for pendingID: UUID)

    func isValidActiveV2TargetSampleUID(_ uid: String?) -> Bool
    func findExistingV2Sources(forFilePath path: String, ownedBySampleUID sampleUID: String) -> [AssetRecord]
    func hasStandardizedV2Dataset(sourceIDs: [String], sampleUID: String) -> Bool
}
