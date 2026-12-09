import AppKit
import Foundation
import SpinLabDomain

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
                fallbackName = "\(stored.manifest.workflowLabel) Plot.pdf"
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
            case XYCurvesPlotCodec.format:
                let stored = try XYCurvesPlotCodec.decode(files: loaded.files)
                switch stored.manifest.workflowID {
                case "ahe": return try openAHEPlot(stored: stored, target: target, rootURL: rootURL, service: service)
                case ThreeOmegaWorkspaceStore.formalWorkflowID: return try openThreeOmegaPlot(stored: stored, target: target, rootURL: rootURL, service: service)
                case RTPlotRenderer.formalWorkflowID: return try openRTPlot(stored: stored, target: target, rootURL: rootURL, service: service)
                default: return "This plot was made by a workflow this version cannot open."
                }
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
        stored: XYCurvesPlotCodec.StoredPlot, target: FormalPlotReplaceTarget, rootURL: URL, service: LibraryAssetService
    ) throws -> String? {
        let ahe = workbench.aheWorkspace
        guard let hits = try curvePlotHits(manifest: stored.manifest, rootURL: rootURL, service: service) else {
            return Self.plotDataUnavailable
        }
        let wf = ahe.workflowID
        ahe.prepareToOpenFormalPlot(manifest: stored.manifest, target: target, libraryRootPath: rootURL.path)
        showRestoredPlotSelection(hits: hits, workflowID: wf)
        ahe.runAnalysis(selectedHitsSnapshot: workbench.selectedHitsSnapshot(for: wf))
        return nil
    }

    private func openRTPlot(
        stored: XYCurvesPlotCodec.StoredPlot, target: FormalPlotReplaceTarget, rootURL: URL, service: LibraryAssetService
    ) throws -> String? {
        let rt = workbench.rtWorkspace
        guard let hits = try curvePlotHits(manifest: stored.manifest, rootURL: rootURL, service: service) else {
            return Self.plotDataUnavailable
        }
        let wf = rt.workflowID
        rt.prepareToOpenFormalPlot(manifest: stored.manifest, target: target, libraryRootPath: rootURL.path)
        showRestoredPlotSelection(hits: hits, workflowID: wf)
        rt.runAnalysis(selectedHitsSnapshot: workbench.selectedHitsSnapshot(for: wf))
        return nil
    }

    private func openThreeOmegaPlot(
        stored: XYCurvesPlotCodec.StoredPlot, target: FormalPlotReplaceTarget, rootURL: URL, service: LibraryAssetService
    ) throws -> String? {
        let tw = workbench.threeOmegaWorkspace
        // The RT curve is a dependency, not a sweep: it is restored by the store, not selected as a sweep.
        let rtID = stored.manifest.science.declaredInputs?["rt"]?.split(separator: ":").first.map(String.init)
        var sweepManifest = stored.manifest
        sweepManifest = XYCurvesPlotCodec.Manifest(
            schemaVersion: sweepManifest.schemaVersion, format: sweepManifest.format, title: sweepManifest.title,
            resolvedTitle: sweepManifest.resolvedTitle, savedAt: sweepManifest.savedAt, appVersion: sweepManifest.appVersion,
            workflowID: sweepManifest.workflowID, workflowLabel: sweepManifest.workflowLabel, xAxisLabel: sweepManifest.xAxisLabel,
            yAxisLabel: sweepManifest.yAxisLabel, channelSummary: sweepManifest.channelSummary,
            inputs: sweepManifest.inputs.filter { $0.datasetID != rtID }, sampleUIDs: sweepManifest.sampleUIDs, curves: sweepManifest.curves,
            science: sweepManifest.science, display: sweepManifest.display, showPlotGrid: sweepManifest.showPlotGrid,
            legendAnchor: sweepManifest.legendAnchor, chartStyleOverrides: sweepManifest.chartStyleOverrides,
            globalPlotDefaults: sweepManifest.globalPlotDefaults, curvesSHA256: sweepManifest.curvesSHA256,
            curvesByteLength: sweepManifest.curvesByteLength
        )
        guard let hits = try curvePlotHits(manifest: sweepManifest, rootURL: rootURL, service: service) else { return Self.plotDataUnavailable }
        let wf = tw.workflowID
        tw.prepareToOpenFormalPlot(manifest: stored.manifest, target: target, libraryRootPath: rootURL.path)
        showRestoredPlotSelection(hits: hits, workflowID: wf)
        tw.runAnalysis(selectedHitsSnapshot: workbench.selectedHitsSnapshot(for: wf))
        return nil
    }

    private static var plotDataUnavailable: String {
        "The data behind this plot is no longer available (a sample may be in the Trash)."
    }

    /// One hit per input Dataset, limited to the channels the stored curves were made from; `nil` when any
    /// Dataset is gone, no longer belongs to this workflow, or lost one of those channels.
    private func curvePlotHits(
        manifest: XYCurvesPlotCodec.Manifest, rootURL: URL, service: LibraryAssetService
    ) throws -> [WorkflowMeasurementSearchHit]? {
        let wanted = Set(manifest.inputs.map(\.datasetID))
        let catalog = try service.listMeasurementCatalog(rootURL: rootURL)
        let entries = catalog.datasets.filter { wanted.contains($0.datasetID) }
        guard Set(entries.map(\.datasetID)) == wanted,
              let registration = WorkbenchV2InputRegistry.registration(forWorkflowID: manifest.workflowID),
              entries.allSatisfy({ registration.accepts($0) }) else { return nil }
        var hits: [WorkflowMeasurementSearchHit] = []
        for entry in entries {
            var hit = SearchWorkflowMeasurementsUseCase.standardHit(
                entry: entry, registration: registration, displayName: manifest.workflowLabel
            )
            if manifest.workflowID == RTPlotRenderer.formalWorkflowID {
                let used = Set(manifest.inputs.filter { $0.datasetID == entry.datasetID }.map(\.channelID))
                guard used.isSubset(of: Set(hit.channels)) else { return nil }
                hit.channels = hit.channels.filter(used.contains)
            }
            hits.append(hit)
        }
        return hits
    }

    private func showRestoredPlotSelection(hits: [WorkflowMeasurementSearchHit], workflowID: String) {
        workbench.restoreSearchState(results: hits, queryText: workflowID, for: workflowID)
        workbench.seedSelection(Set(hits.map(\.id)), hits: hits, for: workflowID)
        navigate(to: AppRouteStack(paths: [.workbench, .workbenchWorkflow(id: workflowID)]))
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
