import Foundation
import SpinLabDomain

/// Measurements overview → Workbench: opens a workflow with one Sample's Datasets selected and runs its
/// existing analysis entry once. Nothing is saved; the Plot and Result save paths stay separate.
extension SpinLabAppState {

    /// Returns a message to show when nothing was run, or nil when the analysis was started.
    @discardableResult
    func openWorkbenchForSample(sampleKey: String, workflowID: String) -> String? {
        guard let rootURL = v2LibraryRootURL else { return "No standard Library is open." }
        // The registration id is the Workbench workflow id; a Rule Book id or display name is never used as one.
        guard let registration = WorkbenchV2InputRegistry.registration(forWorkflowID: workflowID),
              let store = analysisStore(for: registration.workflowID) else {
            return "This workbench cannot open standard data yet."
        }
        let wf = registration.workflowID
        let displayName = workbench.workflowDefinitions
            .first { $0.id.caseInsensitiveCompare(wf) == .orderedSame }?.displayName ?? registration.defaultDisplayName
        let hits: [WorkflowMeasurementSearchHit]
        do {
            let catalog = try LibraryAssetService(libraryStore: libraryFeatureStore.libraryStore).listMeasurementCatalog(rootURL: rootURL)
            hits = WorkbenchSampleHandoff.hits(in: catalog, sampleKey: sampleKey, registration: registration, displayName: displayName)
        } catch {
            return error.localizedDescription
        }
        guard !hits.isEmpty else { return "This sample has no \(displayName) data in the standard Library." }
        return handOffToWorkbench(hits: hits, workflowID: wf, isAnalyzing: store.isAnalyzing) { snapshot in
            store.runAnalysis(selectedHitsSnapshot: snapshot)
        }
    }

    /// Selection and run decision for a handoff. `run` is the workflow's own analysis entry and the only
    /// action taken after selecting; nothing is saved here.
    func handOffToWorkbench(
        hits: [WorkflowMeasurementSearchHit], workflowID wf: String, isAnalyzing: Bool,
        run: (WorkbenchSelectedHitsSnapshot) -> Void
    ) -> String? {
        if isAnalyzing {
            // Leave the running analysis and its selection untouched.
            return "An analysis is already running in this Workbench; wait for it to finish, then click again."
        }
        if workbench.selectionMode(for: wf) == .single, hits.count > 1 {
            // One input only: the user picks, the app does not guess.
            showWorkbenchSelection(hits: hits, selecting: [], workflowID: wf, message: "\(hits.count) files for this sample; pick one and press Analyze.")
            return nil
        }
        showWorkbenchSelection(hits: hits, selecting: Set(hits.map(\.id)), workflowID: wf, message: "Opened from Measurements (\(hits.count) hit(s)).")
        run(workbench.selectedHitsSnapshot(for: wf))
        return nil
    }

    /// The one path that shows hits in a workflow's Workbench: search state, selection, navigation.
    func showWorkbenchSelection(hits: [WorkflowMeasurementSearchHit], selecting ids: Set<String>, workflowID: String, message: String) {
        workbench.restoreSearchState(results: hits, queryText: workflowID, for: workflowID, message: message)
        workbench.seedSelection(ids, hits: hits, for: workflowID)
        navigate(to: AppRouteStack(paths: [.workbench, .workbenchWorkflow(id: workflowID)]))
    }

    private func analysisStore(for wf: String) -> (any WorkbenchWorkspaceProviding)? {
        switch workbench.workflowKind(for: wf) {
        case .ahe: return workbench.aheWorkspace
        case .threeOmega: return workbench.threeOmegaWorkspace
        case .xyRotation: return workbench.xyRotationWorkspace
        case .iv: return workbench.ivWorkspace
        case .rsm: return workbench.rsmWorkspace
        case .rt: return workbench.rtWorkspace
        case .afm: return workbench.afmWorkspace
        case nil: return nil
        }
    }
}
