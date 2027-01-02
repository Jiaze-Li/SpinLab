import Foundation
import SpinLabCore

/// Shared by every Workbench workflow that saves formal Plots. The shell shows the two actions
/// for conforming stores even before analysis, with an explanation when disabled.
@MainActor
protocol FormalPlotSaving: AnyObject {
    /// Why saving is unavailable right now, or nil when it can proceed.
    func formalPlotUnavailableReason(currentRootURL: URL?) -> String?
    var formalPlotSaveSubject: FormalPlotSaveSubject? { get }
    var openedFormalPlot: FormalPlotReplaceTarget? { get }
    var isSavingFormalPlot: Bool { get }
    /// Plain-language description of what is being saved, for the Plot Selector's old → new summary.
    var formalPlotSubjectDescription: String { get }
    func saveFormalPlot(
        mode: FormalPlotSaveMode, currentRootURL: URL?, service: LibraryAssetService?, onComplete: (() -> Void)?
    )
}

/// A Workbench store whose formal Plot is stored as `xy_curves_plot_v1` (AHE, RT, 3ω). Saving, replacing and
/// retry identity are the same for all of them; each store only says what it analyzed and how.
@MainActor
protocol XYCurvesFormalPlotHost: FormalPlotCommitting {
    var analysisCapture: XYCurvesAnalysisCapture? { get }
    /// True while the figure may not match the current analysis or controls.
    var isFigureOutOfDate: Bool { get }
    /// What to tell the user while saving is blocked by `isFigureOutOfDate`.
    var figureOutOfDateReason: String { get }
    var isRunningAnalysis: Bool { get }
    var figureTabState: TabRenderState { get }
    var figurePNG: Data? { get }
    var figurePayload: WorkbenchPlotPayload? { get }
    var figureShowsGrid: Bool { get }
    var figureLegendAnchor: String { get }
    var figureStyleOverrides: [String: String] { get }
    var globalPlotDefaults: [String: String] { get }
    var formalPlotWorkflowID: String { get }
    var formalPlotWorkflowLabel: String { get }
    var formalPlotVariantKey: String? { get }
    var formalPlotScience: XYCurvesPlotCodec.ScienceParameters { get }
    var formalPlotSampleNames: [String] { get }
}

/// A store that draws through its `tabs` shows exactly what the active tab shows.
extension XYCurvesFormalPlotHost where Self: WorkbenchTabRenderedPlotStore {
    var figureTabState: TabRenderState { tabs.activeState }
    var figurePNG: Data? { tabs.activeImageData }
    var figurePayload: WorkbenchPlotPayload? { tabs.activeManifestPayload }
    var figureShowsGrid: Bool { tabs.showPlotGrid }
    var figureLegendAnchor: String { tabs.legendAnchor }
    var figureStyleOverrides: [String: String] { tabs.chartStyleOverrides }
}

extension XYCurvesFormalPlotHost {
    var figureOutOfDateReason: String { "The preview is out of date. Wait for it to render, then save." }
    var formalPlotVariantKey: String? { nil }

    var formalPlotSubjectDescription: String {
        let names = Set(analysisCapture?.inputs.map(\.datasetID) ?? []).count
        let channels = Set(analysisCapture?.inputs.map(\.channelID) ?? []).sorted().joined(separator: ", ")
        return [formalPlotSampleNames.joined(separator: ", "), "\(names) file(s)", channels]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var formalPlotSaveSubject: FormalPlotSaveSubject? {
        guard let capture = analysisCapture else { return nil }
        return FormalPlotSaveSubject(
            inputs: Set(capture.inputs.map { PlotInputKey(datasetID: $0.datasetID, channelID: $0.channelID) }),
            sampleUIDs: Set(capture.sampleUIDsByDataset.values), workflowLabel: formalPlotWorkflowLabel,
            openedPlotID: openedFormalPlotTarget?.plotID,
            variantKey: formalPlotVariantKey
        )
    }

    func formalPlotUnavailableReason(currentRootURL: URL?) -> String? {
        guard currentRootURL != nil else {
            return "Open a Library to save a plot."
        }
        if LibraryWriteLease.shared.isReadOnly { return LibraryWriteLease.readOnlyMessage }
        guard analysisCapture != nil else {
            return "Open measurements from the standard Library and run Analyze to save a plot."
        }
        guard !isRunningAnalysis else { return "Analysis is still running." }
        guard !isFigureOutOfDate, figurePNG != nil, figurePayload != nil else {
            return figureOutOfDateReason
        }
        return nil
    }

    func saveFormalPlot(
        mode: FormalPlotSaveMode, currentRootURL: URL?, service: LibraryAssetService? = nil, onComplete: (() -> Void)? = nil
    ) {
        guard !isSavingFormalPlot else { return }
        guard let rootURL = currentRootURL, let capture = analysisCapture, !isRunningAnalysis, !isFigureOutOfDate,
              let png = figurePNG, let payload = figurePayload else {
            saveMessage = "Nothing to save yet. Run Analyze first."
            return
        }
        let bindings: [XYCurvesPlotCodec.CurveBinding], inputs: [PlotInputRef]
        switch XYCurvesFormalPlotContent.align(series: payload.series, capture: capture) {
        case let .success(aligned): (bindings, inputs) = aligned
        case let .failure(problem): saveMessage = problem.localizedDescription; return
        }

        let display = figureTabState
        let science = formalPlotScience
        let workflowID = formalPlotWorkflowID, workflowLabel = formalPlotWorkflowLabel
        let savedTitle = display.titleOverride.isEmpty ? payload.title : display.titleOverride
        let sampleUIDs = capture.sampleUIDsByDataset
        let series = payload.series
        let xLabel = payload.axisMapping.xField, yLabel = payload.axisMapping.yField
        let showGrid = figureShowsGrid, anchor = figureLegendAnchor
        let styleOverrides = figureStyleOverrides, globals = globalPlotDefaults
        let capturedRoot = URL(fileURLWithPath: capture.libraryRootPath, isDirectory: true)
        let fingerprint = "\(mode)|\(inputs)|\(science)|\(display)|\(savedTitle)|\(styleOverrides)|\(showGrid)"
        commitFormalPlot(
            mode: mode, inputs: inputs, fingerprint: fingerprint, capturedRoot: capturedRoot, rootURL: rootURL,
            service: service, onComplete: onComplete
        ) {
            try XYCurvesFormalPlotContent.encode(
                series: series, bindings: bindings, inputs: inputs, sampleUIDsByDataset: sampleUIDs, png: png, title: savedTitle,
                xAxisLabel: xLabel, yAxisLabel: yLabel, science: science, display: display, showPlotGrid: showGrid,
                legendAnchor: anchor, chartStyleOverrides: styleOverrides, globalPlotDefaults: globals,
                workflowID: workflowID, workflowLabel: workflowLabel, savedAt: Date(), appVersion: AppVersion.current
            )
        }
    }
}

/// A standard-dataset run captured for formal Plot saving cannot be stored as a V1 Analysis Pack.
/// 3ω overrides this with `!hasStandardSweeps` because mixed/scaling runs can carry standard sweeps
/// without an active `analysisCapture`.
extension AnalysisPackProviding where Self: XYCurvesFormalPlotHost {
    var packSupported: Bool { analysisCapture == nil }
}
