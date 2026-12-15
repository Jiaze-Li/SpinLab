import Foundation
import SpinLabCore

/// What one run read from the Library: the exact Dataset revisions and channels behind each curve.
struct XYCurvesAnalysisCapture: Equatable, Sendable {
    let libraryRootPath: String
    /// One per (Dataset, channel) that produced a curve, at the revision that was read.
    let inputs: [PlotInputRef]
    let sampleUIDsByDataset: [String: String]
    let bindings: [XYCurvesPlotCodec.CurveBinding]
    /// Datasets the figure depends on without drawing a curve from them (3ω: the RT curve). Also listed in `inputs`.
    var auxiliaryInputs: [PlotInputRef] = []
}

/// A Workbench store whose formal Plot is stored as `xy_curves_plot_v1` (AHE, RT). Saving, replacing and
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

    func usesFormalPlotSave(isV2Library: Bool) -> Bool { isV2Library && analysisCapture != nil }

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

    func setOpenedFormalPlot(_ target: FormalPlotReplaceTarget?) {
        openedFormalPlotTarget = target
    }

    func formalPlotUnavailableReason(currentRootURL: URL?, isV2Library: Bool) -> String? {
        guard isV2Library, currentRootURL != nil else {
            return "Saving a plot needs a standard (V2) Library. Migrate this Library first."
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

/// What a formal `xy_curves_plot_v1` Plot is made of, from a drawn figure and what its run read. The
/// Workbench save and automatic plotting (#452) both build their Plot here.
enum XYCurvesFormalPlotContent {
    enum Problem: LocalizedError, Equatable {
        case untraceableCurve
        case nothingToSave

        var errorDescription: String? {
            switch self {
            case .untraceableCurve: return "A curve in the figure cannot be traced to its data, so the plot was not saved."
            case .nothingToSave: return "Nothing to save yet. Run Analyze first."
            }
        }
    }

    /// Only the curves actually in the figure are inputs; each is aligned with the Dataset/channel it came
    /// from. Datasets the figure depends on without a curve of their own (`auxiliaryInputs`) are added.
    static func align(
        series: [WorkbenchPlotSeries], capture: XYCurvesAnalysisCapture
    ) -> Result<(bindings: [XYCurvesPlotCodec.CurveBinding], inputs: [PlotInputRef]), Problem> {
        var bindings: [XYCurvesPlotCodec.CurveBinding] = []
        for curve in series {
            guard let identity = curve.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey],
                  let binding = capture.bindings.first(where: { $0.identityKey == identity }) else {
                return .failure(.untraceableCurve)
            }
            bindings.append(binding)
        }
        let revisionByKey = Dictionary(
            capture.inputs.map { (PlotInputKey(datasetID: $0.datasetID, channelID: $0.channelID), $0.revision) },
            uniquingKeysWith: { first, _ in first }
        )
        var inputs: [PlotInputRef] = []
        var seen = Set<PlotInputKey>()
        for binding in bindings {
            let key = PlotInputKey(datasetID: binding.datasetID, channelID: binding.channelID)
            guard seen.insert(key).inserted, let revision = revisionByKey[key] else { continue }
            inputs.append(PlotInputRef(datasetID: binding.datasetID, channelID: binding.channelID, revision: revision))
        }
        for extra in capture.auxiliaryInputs where seen.insert(PlotInputKey(datasetID: extra.datasetID, channelID: extra.channelID)).inserted {
            inputs.append(extra)
        }
        return inputs.isEmpty ? .failure(.nothingToSave) : .success((bindings, inputs))
    }

    static func encode(
        series: [WorkbenchPlotSeries], bindings: [XYCurvesPlotCodec.CurveBinding], inputs: [PlotInputRef],
        sampleUIDsByDataset: [String: String], png: Data, title: String, xAxisLabel: String, yAxisLabel: String,
        science: XYCurvesPlotCodec.ScienceParameters, display: TabRenderState, showPlotGrid: Bool, legendAnchor: String,
        chartStyleOverrides: [String: String], globalPlotDefaults: [String: String],
        workflowID: String, workflowLabel: String, savedAt: Date, appVersion: String
    ) throws -> StandardizedDatasetContent {
        try XYCurvesPlotCodec.encode(
            series: series, bindings: bindings, inputs: inputs, sampleUIDsByDataset: sampleUIDsByDataset, png: png,
            title: title, resolvedTitle: title, xAxisLabel: xAxisLabel, yAxisLabel: yAxisLabel,
            science: science, display: display, showPlotGrid: showPlotGrid, legendAnchor: legendAnchor,
            chartStyleOverrides: chartStyleOverrides, globalPlotDefaults: globalPlotDefaults,
            workflowID: workflowID, workflowLabel: workflowLabel,
            channelSummary: Set(inputs.map(\.channelID)).sorted().joined(separator: ", "),
            savedAt: savedAt, appVersion: appVersion
        )
    }

    /// The whole Plot for a drawn figure, titled as the Workbench titles a save (the display title, else the payload's).
    static func make(
        payload: WorkbenchPlotPayload, capture: XYCurvesAnalysisCapture, png: Data, display: TabRenderState,
        science: XYCurvesPlotCodec.ScienceParameters, showPlotGrid: Bool, legendAnchor: String,
        chartStyleOverrides: [String: String], globalPlotDefaults: [String: String],
        workflowID: String, workflowLabel: String, savedAt: Date, appVersion: String
    ) throws -> (content: StandardizedDatasetContent, inputs: [PlotInputRef]) {
        let aligned = try align(series: payload.series, capture: capture).get()
        let title = display.titleOverride.isEmpty ? payload.title : display.titleOverride
        let content = try encode(
            series: payload.series, bindings: aligned.bindings, inputs: aligned.inputs, sampleUIDsByDataset: capture.sampleUIDsByDataset,
            png: png, title: title, xAxisLabel: payload.axisMapping.xField, yAxisLabel: payload.axisMapping.yField,
            science: science, display: display, showPlotGrid: showPlotGrid, legendAnchor: legendAnchor,
            chartStyleOverrides: chartStyleOverrides, globalPlotDefaults: globalPlotDefaults,
            workflowID: workflowID, workflowLabel: workflowLabel, savedAt: savedAt, appVersion: appVersion
        )
        return (content, aligned.inputs)
    }
}
