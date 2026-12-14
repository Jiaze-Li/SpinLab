import Foundation
import SpinLabDomain

/// Format-specific PDF redraw and Workbench reopen helpers for formal Plots, kept out of
/// `SpinLabAppState` so adding a Plot format does not grow the app-state type.
enum FormalPlotAppDispatcher {
    @MainActor
    static func renderPDF(
        loaded: (row: PlotAssetRow, files: [String: Data]),
        styleDefaults: [String: String]
    ) throws -> (pdf: Data, fallbackName: String)? {
        switch loaded.row.record.format {
        case AFMPlotCodec.format:
            let stored = try AFMPlotCodec.decode(files: loaded.files)
            return (try AFMPlotCodec.render(stored: stored, styleDefaults: styleDefaults).pdfData, "AFM Plot.pdf")
        case XYCurvesPlotCodec.format:
            let stored = try XYCurvesPlotCodec.decode(files: loaded.files)
            return (try XYCurvesPlotCodec.render(stored: stored, styleDefaults: styleDefaults).pdfData, "\(stored.manifest.workflowLabel) Plot.pdf")
        case RSMPlotCodec.format:
            let stored = try RSMPlotCodec.decode(files: loaded.files)
            return (try RSMPlotCodec.render(stored: stored, styleDefaults: styleDefaults).pdfData, "RSM Plot.pdf")
        default:
            return nil
        }
    }

    @MainActor
    static func openRSMPlot(
        loaded: (row: PlotAssetRow, files: [String: Data]),
        target: FormalPlotReplaceTarget,
        rootURL: URL,
        service: LibraryAssetService,
        workbench: WorkbenchFeatureStore,
        showSelection: ([WorkflowMeasurementSearchHit], String) -> Void
    ) throws -> String? {
        let rsm = workbench.rsmWorkspace
        let stored = try RSMPlotCodec.decode(files: loaded.files)
        let manifest = stored.manifest
        let catalog = try service.listMeasurementCatalog(rootURL: rootURL)
        guard let registration = WorkbenchV2InputRegistry.registration(forWorkflowID: WorkflowKey.rsm.rawValue),
              let entry = catalog.datasets.first(where: { $0.datasetID == manifest.input.datasetID }),
              registration.accepts(entry) else {
            return "The data behind this plot is no longer available (a sample may be in the Trash)."
        }
        let hit = SearchWorkflowMeasurementsUseCase.standardHit(
            entry: entry, registration: registration, displayName: "RSM"
        )
        let wf = rsm.workflowID
        rsm.prepareToOpenFormalPlot(manifest: manifest, target: target, libraryRootPath: rootURL.path)
        showSelection([hit], wf)
        rsm.runAnalysis(selectedHitsSnapshot: workbench.selectedHitsSnapshot(for: wf))
        return nil
    }
}
