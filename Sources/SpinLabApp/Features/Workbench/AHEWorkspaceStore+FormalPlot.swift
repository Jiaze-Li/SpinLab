import Foundation

/// WP4: AHE is the first non-AFM consumer of the formal Plot save. It reuses `FormalPlotSaving`,
/// `FormalPlotSaveBar`, the Plot Selector and the Library's publish/update/delete paths unchanged;
/// only the content format (`xy_curves_plot_v1`) and the input identity (Dataset + channel) are AHE's.
extension AHEWorkspaceStore {

    /// Binds each curve to the exact Dataset revision and channel it was read from. nil when any curve
    /// has no standard input behind it (path-based or mixed runs cannot be saved as a formal Plot).
    nonisolated static func makeCapture(
        selections: [AHEPlotSelectionItem], ingestion: AHEIngestionResult,
        resolvedInputs: [String: AHEResolvedInput], libraryRootPath: String
    ) -> XYCurvesAnalysisCapture? {
        guard !ingestion.series.isEmpty, !libraryRootPath.isEmpty else { return nil }
        var selectionByIdentity: [String: AHEPlotSelectionItem] = [:]
        for selection in selections {
            selectionByIdentity[BuildAHEResultCandidatesUseCase.seriesIdentityKey(for: selection)] = selection
        }
        var inputs: [PlotInputRef] = []
        var samples: [String: String] = [:]
        var bindings: [XYCurvesPlotCodec.CurveBinding] = []
        for series in ingestion.series {
            guard let identity = series.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey],
                  let selection = selectionByIdentity[identity], selection.inputRef != nil,
                  let resolved = resolvedInputs[selection.inputKey] else { return nil }
            let channel = selection.channel.rawValue
            inputs.append(PlotInputRef(datasetID: resolved.datasetID, channelID: channel, revision: resolved.revision))
            samples[resolved.datasetID] = resolved.sampleUID
            bindings.append(XYCurvesPlotCodec.CurveBinding(
                identityKey: identity, sampleUID: resolved.sampleUID, datasetID: resolved.datasetID, channelID: channel
            ))
        }
        return XYCurvesAnalysisCapture(libraryRootPath: libraryRootPath, inputs: inputs, sampleUIDsByDataset: samples, bindings: bindings)
    }

    /// Loads a stored Plot's effective settings before re-running Analyze on its Datasets. The typed title and
    /// display choices belong to this Plot, so they survive the analysis; the science parameters are restored too.
    func prepareToOpenFormalPlot(
        manifest: XYCurvesPlotCodec.Manifest, target: FormalPlotReplaceTarget, libraryRootPath: String
    ) {
        lastLibraryRootPath = libraryRootPath
        minGapFraction = manifest.science.minGapFraction
        tabs.showPlotGrid = manifest.showPlotGrid
        tabs.legendAnchor = manifest.legendAnchor
        tabs.chartStyleOverrides = manifest.chartStyleOverrides
        tabs.restoreStates([AHEWorkbenchTab.ahe.rawValue: manifest.display]) { AHEWorkbenchTab(rawValue: $0) }
        openedFormalPlotTarget = target
    }
}

extension AHEWorkspaceStore: XYCurvesFormalPlotHost {
    var isFigureOutOfDate: Bool { isDisplayRendering }
    var isRunningAnalysis: Bool { isPlotRendering }
    var figureTabState: TabRenderState { tabs.activeState }
    var figurePNG: Data? { tabs.activeImageData }
    var figurePayload: WorkbenchPlotPayload? { tabs.activeManifestPayload }
    var figureShowsGrid: Bool { tabs.showPlotGrid }
    var figureLegendAnchor: String { tabs.legendAnchor }
    var figureStyleOverrides: [String: String] { tabs.chartStyleOverrides }
    var formalPlotWorkflowID: String { "ahe" }
    var formalPlotWorkflowLabel: String { "AHE" }
    var formalPlotSampleNames: [String] { lastRenderedSampleKeys }
    var formalPlotScience: XYCurvesPlotCodec.ScienceParameters {
        XYCurvesPlotCodec.ScienceParameters(
            methodID: "ahe_ordinary_hall_linear_v1", fieldUnit: fieldDisplayUnit, minGapFraction: minGapFraction
        )
    }
}
