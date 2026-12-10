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
protocol XYCurvesFormalPlotHost: FormalPlotSaving {
    var saveMessage: String? { get set }
    var openedFormalPlotTarget: FormalPlotReplaceTarget? { get set }
    var isSavingFormalPlot: Bool { get set }
    var pendingFormalPlotSave: (fingerprint: String, operationID: String)? { get set }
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
            openedPlotID: openedFormalPlotTarget?.plotID
        )
    }

    var openedFormalPlot: FormalPlotReplaceTarget? { openedFormalPlotTarget }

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
        // Only the curves actually in the figure are inputs; align each with the Dataset/channel it came from.
        var bindings: [XYCurvesPlotCodec.CurveBinding] = []
        for curve in payload.series {
            guard let identity = curve.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey],
                  let binding = capture.bindings.first(where: { $0.identityKey == identity }) else {
                saveMessage = "A curve in the figure cannot be traced to its data, so the plot was not saved."
                return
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
        guard !inputs.isEmpty else { saveMessage = "Nothing to save yet. Run Analyze first."; return }

        let display = figureTabState
        let science = formalPlotScience
        let workflowID = formalPlotWorkflowID, workflowLabel = formalPlotWorkflowLabel
        let savedTitle = display.titleOverride.isEmpty ? payload.title : display.titleOverride
        let channelSummary = Set(inputs.map(\.channelID)).sorted().joined(separator: ", ")
        let sampleUIDs = capture.sampleUIDsByDataset
        let series = payload.series
        let xLabel = payload.axisMapping.xField, yLabel = payload.axisMapping.yField
        let showGrid = figureShowsGrid, anchor = figureLegendAnchor
        let styleOverrides = figureStyleOverrides, globals = globalPlotDefaults
        let capturedRoot = URL(fileURLWithPath: capture.libraryRootPath, isDirectory: true)
        let fingerprint = "\(mode)|\(inputs)|\(science)|\(display)|\(savedTitle)|\(styleOverrides)|\(showGrid)"
        let operationID: String
        if let pending = pendingFormalPlotSave, pending.fingerprint == fingerprint {
            operationID = pending.operationID   // the same request retried: the service resolves it idempotently
        } else {
            operationID = "plot-save-\(UUID().uuidString)"
            pendingFormalPlotSave = (fingerprint, operationID)
        }
        isSavingFormalPlot = true
        saveMessage = nil
        let assetService = service ?? LibraryAssetService(libraryStore: LibraryStore())
        let savedKeys = Set(inputs.map { PlotInputKey(datasetID: $0.datasetID, channelID: $0.channelID) })

        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<PlotCommitResult, Error> in
                do {
                    let content = try XYCurvesPlotCodec.encode(
                        series: series, bindings: bindings, inputs: inputs, sampleUIDsByDataset: sampleUIDs, png: png,
                        title: savedTitle, resolvedTitle: savedTitle, xAxisLabel: xLabel, yAxisLabel: yLabel,
                        science: science, display: display, showPlotGrid: showGrid, legendAnchor: anchor,
                        chartStyleOverrides: styleOverrides, globalPlotDefaults: globals,
                        workflowID: workflowID, workflowLabel: workflowLabel, channelSummary: channelSummary,
                        savedAt: Date(), appVersion: AppVersion.current
                    )
                    switch mode {
                    case .new:
                        return .success(try assetService.publishPlot(
                            content: content, inputs: inputs, operationID: operationID,
                            capturedRootURL: capturedRoot, rootURL: rootURL
                        ))
                    case let .replace(target):
                        let same = Set(target.expectedInputs) == savedKeys
                        return .success(try assetService.updatePlot(
                            plotID: target.plotID, expectedPlotRevision: target.expectedRevision,
                            expectedUpstream: target.expectedInputs, newInputs: inputs,
                            mode: same ? .sameSet : .manualSwap, content: content, operationID: operationID,
                            capturedRootURL: capturedRoot, rootURL: rootURL
                        ))
                    }
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            self.isSavingFormalPlot = false
            switch outcome {
            case let .success(result):
                self.pendingFormalPlotSave = nil
                self.openedFormalPlotTarget = FormalPlotReplaceTarget(
                    plotID: result.plotID, expectedRevision: result.revision,
                    expectedInputs: savedKeys.sorted { ($0.datasetID, $0.channelID ?? "") < ($1.datasetID, $1.channelID ?? "") }
                )
                switch mode {
                case .new: self.saveMessage = "Saved a new plot to the Library."
                case .replace: self.saveMessage = "Replaced the plot in the Library."
                }
                onComplete?()
            case let .failure(error):
                var message = error.localizedDescription
                if case .replace = mode { message += " Use New Plot to keep your result." }
                self.saveMessage = message
            }
        }
    }
}
