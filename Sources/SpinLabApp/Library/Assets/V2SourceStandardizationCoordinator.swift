import Foundation
import SpinLabDomain

/// WP1 step ④ for one already stored Source: choose the adapter by container format, remember an
/// automatic-plot intent *before* standardizing, run the independent standardize step, and hand
/// back the trigger bound to that very receipt. Used by the Inbox apply and by the Library's
/// "Standardize again" action, so both go through one function.
struct V2SourceStandardizationCoordinator {
    let service: LibraryAssetService
    let rootURL: URL

    struct Outcome {
        let result: StandardizationResult
        let autoPlotTrigger: AutoPlotTrigger?
    }

    /// The applied preset of the confirmed workflow as the coordinator sees it now; no workflow, no
    /// preset or automation off means no intent. Any workflow with a preset file plots automatically.
    func currentAutoPlotIntent(workflowID: String?) -> AutoPlotIntent? {
        guard let workflowID, !workflowID.isEmpty else { return nil }
        return service.autoPlotPresets.currentAutoPlotIntent(workflowID: workflowID, rootURL: rootURL)
    }

    /// AFM plots one Dataset of the AFM container; another workflow's intent applies only to a file confirmed
    /// into that same workflow, never to whatever else happens to have an adapter.
    private func intentApplies(
        _ intent: AutoPlotIntent, to adapter: (any AssetStandardizationAdapter)?, confirmedWorkflowID: String?
    ) -> Bool {
        guard let adapter else { return false }
        guard let intentWorkflow = intent.workflowID else { return adapter is AFMIBWStandardizationAdapter }
        return WorkflowKey.isSame(intentWorkflow, confirmedWorkflowID)
    }

    /// An already standardized Source never gets a new follow-up: a repeat must not plot again.
    private func hasDatasets(sourceID: String, sampleUID: String) throws -> Bool {
        try service.sourceStatusSummaries(forSampleUID: sampleUID, rootURL: rootURL)
            .contains { $0.sourceID == sourceID && $0.datasetCount > 0 }
    }

    func standardize(
        sourceID: String, sampleUID: String, operationID: String, fileName: String,
        confirmedWorkflowID: String?, autoPlotIntent: AutoPlotIntent?, mappingProfileID: String? = nil
    ) throws -> Outcome {
        let adapter = StandardizationAdapterRegistry.adapter(fileName: fileName, confirmedWorkflowID: confirmedWorkflowID)
        if let autoPlotIntent, intentApplies(autoPlotIntent, to: adapter, confirmedWorkflowID: confirmedWorkflowID),
           try !service.operationExists(operationID, rootURL: rootURL),
           try !hasDatasets(sourceID: sourceID, sampleUID: sampleUID) {
            // Written before the standardize call so a crash in between never forgets the intent.
            try service.recordFollowup(
                standardizeOperationID: operationID, sourceID: sourceID, kind: LibraryAssetService.autoPlotFollowupKind,
                requestJSON: service.encodeJSON(autoPlotIntent), rootURL: rootURL
            )
        }
        let result = try service.standardizeSource(
            sourceID: sourceID, adapter: adapter, operationID: operationID, rootURL: rootURL, mappingProfileID: mappingProfileID
        )
        guard case let .standardized(datasetIDs, revision) = result,
              let stored = try service.followupIntent(standardizeOperationID: operationID, rootURL: rootURL) else {
            return Outcome(result: result, autoPlotTrigger: nil)
        }
        return Outcome(
            result: result,
            autoPlotTrigger: AutoPlotTrigger(
                datasetIDs: datasetIDs, datasetRevision: revision, sampleUID: sampleUID, intent: stored, rootURL: rootURL,
                standardizeOperationID: operationID
            )
        )
    }
}

/// Handed to the automatic-plot runner once an ingest has committed. Carries the *persisted* intent,
/// so a replay of an old ingest cannot be turned into a new task by a later preset.
struct AutoPlotTrigger: Equatable, Sendable {
    let datasetIDs: [String]
    let datasetRevision: Int
    let sampleUID: String
    let intent: AutoPlotIntent
    let rootURL: URL
    /// The standardize step whose follow-up row this trigger fulfils (closed by per-Sample workflows).
    var standardizeOperationID: String? = nil
}
