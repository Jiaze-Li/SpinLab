import Foundation

/// Task 11 P2b: RT's formal Plot. Publishing, replacing and the Plot Selector are the shared
/// `XYCurvesFormalPlotHost`; RT only says which Dataset/channel each curve was read from.
extension RTWorkspaceStore {

    /// nil when any curve has no standard input behind it (path-based or mixed runs cannot be saved).
    nonisolated static func makeCapture(
        results: [RTAnalysisResult], payload: WorkbenchPlotPayload, libraryRootPath: String
    ) -> XYCurvesAnalysisCapture? {
        guard !results.isEmpty, !libraryRootPath.isEmpty, results.allSatisfy({ $0.standardInput != nil }),
              payload.series.count == results.count else { return nil }
        var inputs: [PlotInputRef] = []
        var samples: [String: String] = [:]
        var bindings: [XYCurvesPlotCodec.CurveBinding] = []
        // `payload` is the figure's own; the renderer keeps the order of the non-empty results.
        for (series, result) in zip(payload.series, results) {
            guard let input = result.standardInput,
                  let identity = series.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey] else { return nil }
            inputs.append(PlotInputRef(datasetID: input.datasetID, channelID: input.channelID, revision: input.revision))
            samples[input.datasetID] = input.sampleUID
            bindings.append(XYCurvesPlotCodec.CurveBinding(
                identityKey: identity, sampleUID: input.sampleUID, datasetID: input.datasetID, channelID: input.channelID
            ))
        }
        return XYCurvesAnalysisCapture(libraryRootPath: libraryRootPath, inputs: inputs, sampleUIDsByDataset: samples, bindings: bindings)
    }

    /// Restores a stored Plot's display settings before re-running Analyze on its Datasets.
    func prepareToOpenFormalPlot(manifest: XYCurvesPlotCodec.Manifest, target: FormalPlotReplaceTarget, libraryRootPath: String) {
        lastLibraryRootPath = libraryRootPath
        minGapFraction = manifest.science.minGapFraction
        tabs.showPlotGrid = manifest.showPlotGrid
        tabs.legendAnchor = manifest.legendAnchor
        tabs.chartStyleOverrides = manifest.chartStyleOverrides
        tabs.restoreStates([RTWorkbenchTab.rtCurve.stableKey: manifest.display]) { key in
            RTWorkbenchTab.allCases.first { $0.stableKey == key }
        }
        openedFormalPlotTarget = target
    }
}

extension RTWorkspaceStore: XYCurvesFormalPlotHost {
    var isFigureOutOfDate: Bool { isDisplayRendering || didDisplayRenderFail }
    var figureOutOfDateReason: String {
        didDisplayRenderFail
            ? "The figure could not be redrawn. Change a plot setting to redraw it, then save."
            : "The preview is out of date. Wait for it to render, then save."
    }
    var isRunningAnalysis: Bool { isAnalyzing }
    var figureTabState: TabRenderState { tabs.activeState }
    var figurePNG: Data? { tabs.activeImageData }
    var figurePayload: WorkbenchPlotPayload? { tabs.activeManifestPayload }
    var figureShowsGrid: Bool { tabs.showPlotGrid }
    var figureLegendAnchor: String { tabs.legendAnchor }
    var figureStyleOverrides: [String: String] { tabs.chartStyleOverrides }
    var formalPlotWorkflowID: String { RTPlotRenderer.formalWorkflowID }
    var formalPlotWorkflowLabel: String { "RT" }
    var formalPlotScience: XYCurvesPlotCodec.ScienceParameters {
        XYCurvesPlotCodec.ScienceParameters(methodID: "rt_linear_rxx_vs_temperature_v1", fieldUnit: nil, minGapFraction: minGapFraction)
    }
}
