import Foundation
import SpinLabCore

// App implements the context protocol each area declares, so no area names SpinLabAppState.
// Most requirements are existing members; the adapters below keep App's snapshot and the
// Workbench's internals out of the areas' protocols.
extension SpinLabAppState: RulesAppContext, PublishAppContext, WorkbenchAppContext, InboxAppContext, LibraryAppContext {

    func showWorkbenchWorkflow(id: String) { navigate(to: AppRouteStack(paths: [.workbench, .workbenchWorkflow(id: id)])) }

    // MARK: Inbox

    func inboxViewInteractionState() -> InboxInteractionState {
        interactionValue(\.inboxView)
    }

    func updateInboxViewInteractionState(_ state: InboxInteractionState, source: String) {
        updateInteractionValue(\.inboxView, to: state, source: source)
    }

    func inboxWorkspace(for pendingID: UUID) -> InboxPendingWorkspaceState? {
        interactionEntryValue(for: pendingID, in: \.inboxWorkspaceByPendingID)
    }

    func updateInboxWorkspace(_ workspace: InboxPendingWorkspaceState?, for pendingID: UUID, source: String) {
        updateInteractionEntryValue(for: pendingID, in: \.inboxWorkspaceByPendingID, value: workspace, source: source)
    }

    func conditionLabel(for definitionID: String) -> String {
        workbenchFeatureStore.conditionLabel(for: definitionID)
    }

    // MARK: Library

    func libraryViewInteractionState() -> LibraryInteractionState {
        interactionValue(\.libraryView)
    }

    func updateLibraryViewInteractionState(_ state: LibraryInteractionState, source: String) {
        updateInteractionValue(\.libraryView, to: state, source: source)
    }

    var workbenchWorkflowDefinitions: [WorkflowDefinition] {
        workbenchFeatureStore.workflowDefinitions
    }

    var aheResultPersistCount: Int {
        workbenchFeatureStore.aheWorkspace.persistCount
    }

    var autoPlotReports: [AutoPlotReport] {
        afmAutoPlotRunner.reports
    }

    var autoPlotReportVersion: Int {
        afmAutoPlotRunner.reportVersion
    }

    func latestAutoPlotReport(datasetID: String) -> AutoPlotReport? {
        afmAutoPlotRunner.latestReport(datasetID: datasetID)
    }

    // The Library calls these without the optional parameters (completion, note, test transports).

    func syncLibraryFromRegistry() {
        syncLibraryFromRegistry(onComplete: nil)
    }

    func exportAuditTrail(to destinationURL: URL) throws -> AppLogger.AuditTrailExportSummary {
        try exportAuditTrail(to: destinationURL, note: nil)
    }

    func pickUpPhoneSamples(manual: Bool) {
        pickUpPhoneSamples(manual: manual, tokenProvider: nil, makeTransport: nil, makeOpsTransport: nil)
    }
}
