import AppKit
import Foundation

/// Formal Plot access for the Library and the Workbench: summaries, Open, permanent delete, PDF export.
/// All reads go through `LibraryAssetService`; nothing here reads SQLite or storage files itself.
extension SpinLabAppState {

    private var formalPlotService: LibraryAssetService {
        LibraryAssetService(libraryStore: libraryFeatureStore.libraryStore)
    }

    func loadFormalPlotSummaries() -> Result<[FormalPlotSummary], Error> {
        guard let rootURL = v2LibraryRootURL else { return .success([]) }
        let service = formalPlotService
        return Result { try FormalPlotLibrary(service: service).summaries(rootURL: rootURL) }
    }

    func formalPlotThumbnail(plotID: String) -> Data? {
        guard let rootURL = v2LibraryRootURL else { return nil }
        return FormalPlotLibrary(service: formalPlotService).png(plotID: plotID, rootURL: rootURL)
    }

    /// Permanent delete of one formal Plot (confirmed by the caller). The Plot's input data stays.
    func planFormalPlotDeletion(plotID: String) -> Result<PermanentDeletionPlan, Error> {
        planV2AssetDeletion(target: .plot(plotID))
    }

    func commitFormalPlotDeletion(plotID: String, plan: PermanentDeletionPlan) -> Result<PermanentDeletionResult, Error> {
        commitV2AssetDeletion(target: .plot(plotID), plan: plan, operationPrefix: "delete-plot-\(plotID)")
    }

    /// Redraws a stored Plot as PDF from its stored numbers alone and asks where to save it.
    func exportFormalPlotPDF(plotID: String, suggestedName: String) -> String? {
        guard let rootURL = v2LibraryRootURL else { return "No standard Library is open." }
        do {
            let loaded = try formalPlotService.loadPlot(plotID: plotID, rootURL: rootURL)
            let pdf: Data
            let fallbackName: String
            switch loaded.row.record.format {
            case AFMPlotCodec.format:
                let stored = try AFMPlotCodec.decode(files: loaded.files)
                pdf = try AFMPlotCodec.render(stored: stored, styleDefaults: workbench.globalPlotDefaults).pdfData
                fallbackName = "AFM Plot.pdf"
            case XYCurvesPlotCodec.format:
                let stored = try XYCurvesPlotCodec.decode(files: loaded.files)
                pdf = try XYCurvesPlotCodec.render(stored: stored, styleDefaults: workbench.globalPlotDefaults).pdfData
                fallbackName = "AHE Plot.pdf"
            default:
                return "This plot format cannot be exported."
            }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = suggestedName.isEmpty ? fallbackName : suggestedName + ".pdf"
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            try pdf.write(to: url, options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Opens a stored Plot in its Workbench: restores the Dataset selection and the effective science and
    /// display settings, re-runs the shared analysis on the Datasets' current revisions, and makes this Plot the
    /// explicit replace target. Returns an error message, or nil on success.
    @discardableResult
    func openFormalPlotInWorkbench(plotID: String) -> String? {
        guard let rootURL = v2LibraryRootURL else { return "No standard Library is open." }
        let service = formalPlotService
        do {
            let loaded = try service.loadPlot(plotID: plotID, rootURL: rootURL)
            let target = FormalPlotReplaceTarget(
                plotID: plotID, expectedRevision: loaded.row.record.currentRevision, expectedInputs: loaded.row.inputs
            )
            switch loaded.row.record.format {
            case AFMPlotCodec.format: return try openAFMPlot(loaded: loaded, target: target, rootURL: rootURL, service: service)
            case XYCurvesPlotCodec.format: return try openAHEPlot(loaded: loaded, target: target, rootURL: rootURL, service: service)
            default: return "This plot format cannot be opened."
            }
        } catch {
            return error.localizedDescription
        }
    }

    private func openAFMPlot(
        loaded: (row: PlotAssetRow, files: [String: Data]), target: FormalPlotReplaceTarget, rootURL: URL, service: LibraryAssetService
    ) throws -> String? {
        let afm = workbench.afmWorkspace
        let stored = try AFMPlotCodec.decode(files: loaded.files)
        let manifest = stored.manifest
        guard let summary = try service.listAnalysisDatasets(format: AFMDatasetCodec.format, rootURL: rootURL)
            .first(where: { $0.datasetID == manifest.input.datasetID }) else {
            return "The data behind this plot is no longer available (its sample may be in the Trash)."
        }
        let hit = SearchWorkflowMeasurementsUseCase.standardHit(summary: summary, displayName: "AFM")
        let wf = afm.workflowID
        afm.prepareToOpenFormalPlot(manifest: manifest, target: target, libraryRootPath: rootURL.path)
        workbench.restoreSearchState(results: [hit], queryText: "afm", for: wf)
        workbench.seedSelection([hit.id], hits: [hit], for: wf)
        navigate(to: AppRouteStack(paths: [.workbench, .workbenchWorkflow(id: wf)]))
        afm.runAnalysis(selectedHitsSnapshot: workbench.selectedHitsSnapshot(for: wf))
        return nil
    }

    private func openAHEPlot(
        loaded: (row: PlotAssetRow, files: [String: Data]), target: FormalPlotReplaceTarget, rootURL: URL, service: LibraryAssetService
    ) throws -> String? {
        let ahe = workbench.aheWorkspace
        let stored = try XYCurvesPlotCodec.decode(files: loaded.files)
        let manifest = stored.manifest
        let wanted = Set(manifest.inputs.map(\.datasetID))
        let catalog = try service.listMeasurementCatalog(rootURL: rootURL)
        let entries = catalog.datasets.filter { wanted.contains($0.datasetID) }
        guard Set(entries.map(\.datasetID)) == wanted, let registration = WorkbenchV2InputRegistry.registration(forWorkflowID: "ahe"),
              entries.allSatisfy({ registration.accepts($0) }) else {
            return "The data behind this plot is no longer available (a sample may be in the Trash)."
        }
        let hits = entries.map {
            SearchWorkflowMeasurementsUseCase.standardHit(entry: $0, registration: registration, displayName: "AHE")
        }
        let wf = ahe.workflowID
        ahe.prepareToOpenFormalPlot(manifest: manifest, target: target, libraryRootPath: rootURL.path)
        workbench.restoreSearchState(results: hits, queryText: "ahe", for: wf)
        workbench.seedSelection(Set(hits.map(\.id)), hits: hits, for: wf)
        navigate(to: AppRouteStack(paths: [.workbench, .workbenchWorkflow(id: wf)]))
        ahe.runAnalysis(selectedHitsSnapshot: workbench.selectedHitsSnapshot(for: wf))
        return nil
    }
}

/// Task 7: automatic AFM plotting hooks on the app state.
extension SpinLabAppState {
    /// Re-evaluates unfinished automatic-plot intents whenever a writable v2 Library is opened,
    /// including the one open at launch.
    func wireAutoPlotRecovery() {
        let runner = afmAutoPlotRunner
        let store = libraryFeatureStore
        runner.onPublished = { [weak self] in self?.bumpAppStateRevision() }
        store.onWritableV2LibraryOpened = { [weak runner, weak store] rootURL in
            guard let runner, let store else { return }
            runner.recover(rootURL: rootURL, libraryStore: store.libraryStore)
        }
        if store.libraryWriteState == .writable, let rootURL = v2LibraryRootURL {
            runner.recover(rootURL: rootURL, libraryStore: store.libraryStore)
        }
    }
}
