import Foundation
import SpinLabDomain

/// Measurements overview → Workbench: opens a workflow with one Sample's Datasets selected and runs its
/// existing analysis entry once. Nothing is saved; the Plot and Result save paths stay separate.
@MainActor
struct WorkbenchSampleHandoffCoordinator {
    let context: any WorkbenchAppContext

    /// Returns a message to show when nothing was run, or nil when the analysis was started.
    @discardableResult
    func openForSample(
        sampleKey: String, workflowID: String,
        sourceIDs: Set<String>? = nil, harmonic: Int? = nil, scopeLabel: String? = nil
    ) -> String? {
        guard let rootURL = context.v2LibraryRootURL else { return "No standard Library is open." }
        // The registration id is the Workbench workflow id; a Rule Book id or display name is never used as one.
        guard let registration = WorkbenchV2InputRegistry.registration(forWorkflowID: workflowID),
              let store = analysisStore(for: registration.workflowID) else {
            return "This workbench cannot open standard data yet."
        }
        let wf = registration.workflowID
        let displayName = context.workbench.workflowDefinitions
            .first { $0.id.caseInsensitiveCompare(wf) == .orderedSame }?.displayName ?? registration.defaultDisplayName
        let hits: [WorkflowMeasurementSearchHit]
        do {
            let catalog = try LibraryAssetService(libraryStore: context.library.libraryStore).listMeasurementCatalog(rootURL: rootURL)
            hits = WorkbenchSampleHandoff.hits(
                in: catalog, sampleKey: sampleKey, registration: registration, displayName: displayName, sourceIDs: sourceIDs
            )
        } catch {
            return error.localizedDescription
        }
        guard !hits.isEmpty else { return "This sample has no \(displayName) data in the selected scope." }
        if let harmonic, harmonic >= 2, context.workbench.workflowKind(for: wf) == .threeOmega {
            context.workbench.threeOmegaWorkspace.standardRun.harmonic = harmonic
        }
        let scopeSuffix = scopeLabel.map { " · \($0)" } ?? ""
        return handOff(hits: hits, workflowID: wf, isAnalyzing: store.isAnalyzing, scopeSuffix: scopeSuffix) { snapshot in
            store.runAnalysis(selectedHitsSnapshot: snapshot)
        }
    }

    /// Selection and run decision for a handoff. `run` is the workflow's own analysis entry and the only
    /// action taken after selecting; nothing is saved here.
    func handOff(
        hits: [WorkflowMeasurementSearchHit], workflowID wf: String, isAnalyzing: Bool, scopeSuffix: String = "",
        run: (WorkbenchSelectedHitsSnapshot) -> Void
    ) -> String? {
        if isAnalyzing {
            // Leave the running analysis and its selection untouched.
            return "An analysis is already running in this Workbench; wait for it to finish, then click again."
        }
        showSelection(hits: hits, selecting: Set(hits.map(\.id)), workflowID: wf, message: "Opened from Measurements\(scopeSuffix) (\(hits.count) hit(s)).")
        run(context.workbench.selectedHitsSnapshot(for: wf))
        return nil
    }

    /// The one path that shows hits in a workflow's Workbench: search state, selection, navigation.
    func showSelection(hits: [WorkflowMeasurementSearchHit], selecting ids: Set<String>, workflowID: String, message: String) {
        context.workbench.restoreSearchState(results: hits, queryText: workflowID, for: workflowID, message: message)
        context.workbench.seedSelection(ids, hits: hits, for: workflowID)
        context.showWorkbenchWorkflow(id: workflowID)
    }

    private func analysisStore(for wf: String) -> (any WorkbenchWorkspaceProviding)? {
        let workbench = context.workbench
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
