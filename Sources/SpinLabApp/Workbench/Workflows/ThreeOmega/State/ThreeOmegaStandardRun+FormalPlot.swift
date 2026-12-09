import Foundation
import SpinLabDomain

/// Task 11 P5b: the 3ω field-sweep figures (1ω and nω) as formal Plots (`xy_curves_plot_v1`). Each curve is one
/// Dataset; the Plot also declares what is not a Dataset (harmonic, the device dimensions, the RT curve) so a
/// change of one makes it out of date (K10).
extension ThreeOmegaWorkspaceStore {

    static let formalWorkflowID = "3w"
    static let formalTabs: [ThreeOmegaWorkbenchTab] = [.fieldSweep1omega, .fieldSweep3omega]

    /// Redraws a stored field-sweep figure from its curves alone (no Dataset needed): used for PDF export.
    @MainActor
    static func renderStored(_ stored: XYCurvesPlotCodec.StoredPlot, styleDefaults: [String: String]) throws -> WorkbenchRenderPipeline.Output {
        let m = stored.manifest
        let tab: ThreeOmegaWorkbenchTab = m.science.methodID.hasSuffix("1omega_v1") ? .fieldSweep1omega : .fieldSweep3omega
        let plan = SeriesVisualPlanner.plan(
            SeriesVisualPlanningInput(
                series: stored.series, visualSeriesOrder: m.display.seriesOrder, hiddenSeriesKeys: m.display.hiddenSeriesKeys,
                stackingPolicy: .uniformGapVertical(gapFraction: m.science.minGapFraction)
            )
        )
        let payload = WorkbenchPlotPayload(
            workflowID: formalWorkflowID, workflowDisplayName: "3w", title: m.resolvedTitle,
            axisMapping: WorkbenchAxisMapping(xField: m.xAxisLabel, yField: m.yAxisLabel),
            series: plan.displaySeries, reverseSeriesForLegend: false, seriesReorderable: true
        )
        let tabs = TabRenderManager<ThreeOmegaWorkbenchTab>(defaultTab: tab, showPlotGrid: m.showPlotGrid)
        tabs.chartStyleOverrides = m.chartStyleOverrides
        tabs.legendAnchor = m.legendAnchor
        tabs.restoreStates([tab.stableKey: m.display]) { key in ThreeOmegaWorkbenchTab.allCases.first { $0.stableKey == key } }
        return try WorkbenchRenderPipeline.render(
            tabs.buildPipelineInput(payload: payload, globalPlotDefaults: m.globalPlotDefaults.isEmpty ? styleDefaults : m.globalPlotDefaults, for: tab)
        )
    }

    /// nil unless the figure shown is a field-sweep tab made only from standard Datasets.
    var analysisCapture: XYCurvesAnalysisCapture? {
        guard !lastLibraryRootPath.isEmpty, Self.formalTabs.contains(tabs.activeTab), let result = ingestionResult,
              let payload = tabs.activeManifestPayload, !payload.series.isEmpty,
              result.fieldSweeps.allSatisfy({ $0.standardInput != nil }) else { return nil }
        var byDataset: [String: ThreeOmegaStandardInput] = [:]
        for sweep in result.fieldSweeps { if let input = sweep.standardInput { byDataset[input.datasetID] = input } }
        var inputs: [PlotInputRef] = []
        var samples: [String: String] = [:]
        var bindings: [XYCurvesPlotCodec.CurveBinding] = []
        for series in payload.series {
            guard let identity = series.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey],
                  let ref = series.sourceRef, let input = byDataset[ref] else { return nil }
            inputs.append(PlotInputRef(datasetID: input.datasetID, channelID: measurementFileChannelID, revision: input.revision))
            samples[input.datasetID] = input.sampleUID
            bindings.append(.init(identityKey: identity, sampleUID: input.sampleUID, datasetID: input.datasetID, channelID: measurementFileChannelID))
        }
        var auxiliary: [PlotInputRef] = []
        if let rt = cachedRTResult?.standardInput {
            let ref = PlotInputRef(datasetID: rt.datasetID, channelID: rt.channelID, revision: rt.revision)
            auxiliary.append(ref)
            inputs.append(ref)
            samples[rt.datasetID] = rt.sampleUID
        }
        return XYCurvesAnalysisCapture(
            libraryRootPath: lastLibraryRootPath, inputs: inputs, sampleUIDsByDataset: samples, bindings: bindings, auxiliaryInputs: auxiliary
        )
    }

    /// What the figure declares besides its Datasets.
    var declaredFormalInputs: [String: String] {
        var declared = ["harmonic": "\(shownHarmonic)"]
        var seen = Set<String>()
        for sweep in ingestionResult?.fieldSweeps ?? [] {
            guard let input = sweep.standardInput, let device = input.device, seen.insert(input.sampleUID + device).inserted else { continue }
            let table = standardRun.geometryBySample[input.sampleUID] ?? nil
            declared[SampleDeviceGeometry.declarationKey(sampleUID: input.sampleUID, device: device)] = SampleDeviceGeometry.declaration(table, device: device)
        }
        if let rt = cachedRTResult?.standardInput { declared["rt.dataset"] = rt.datasetID; declared["rt.channel"] = rt.channelID }
        return declared
    }

    /// Loads a stored Plot's settings before re-running Analyze on its Datasets; its RT choice is used without asking again.
    func prepareToOpenFormalPlot(manifest: XYCurvesPlotCodec.Manifest, target: FormalPlotReplaceTarget, libraryRootPath: String) {
        lastLibraryRootPath = libraryRootPath
        minGapFraction = manifest.science.minGapFraction
        if let n = manifest.science.declaredInputs?["harmonic"].flatMap(Int.init), n >= 2 { standardRun.harmonic = n }
        tabs.showPlotGrid = manifest.showPlotGrid
        tabs.legendAnchor = manifest.legendAnchor
        tabs.chartStyleOverrides = manifest.chartStyleOverrides
        let tab: ThreeOmegaWorkbenchTab = manifest.science.methodID.hasSuffix("1omega_v1") ? .fieldSweep1omega : .fieldSweep3omega
        tabs.activeTab = tab
        tabs.restoreStates([tab.stableKey: manifest.display]) { key in ThreeOmegaWorkbenchTab.allCases.first { $0.stableKey == key } }
        if let id = manifest.science.declaredInputs?["rt.dataset"], let channel = manifest.science.declaredInputs?["rt.channel"] {
            standardRun.restoredRTBinding = (id, channel)
        }
        selectedRTHit = nil; cachedRTResult = nil
        standardRun.openedFormalPlotTarget = target
    }
}

extension ThreeOmegaWorkspaceStore: XYCurvesFormalPlotHost {
    var isFigureOutOfDate: Bool { isAnalyzing || isRefreshingTransportDerivedPlots || isAnalyzingRT }
    var isRunningAnalysis: Bool { isAnalyzing }
    var figureTabState: TabRenderState { tabs.activeState }
    var figurePNG: Data? { tabs.activeImageData }
    var figurePayload: WorkbenchPlotPayload? { tabs.activeManifestPayload }
    var figureShowsGrid: Bool { tabs.showPlotGrid }
    var figureLegendAnchor: String { tabs.legendAnchor }
    var figureStyleOverrides: [String: String] { tabs.chartStyleOverrides }
    var formalPlotWorkflowID: String { Self.formalWorkflowID }
    var formalPlotWorkflowLabel: String { "3ω" }
    var formalPlotSampleNames: [String] {
        var seen = Set<String>()
        return (ingestionResult?.fieldSweeps ?? []).compactMap { $0.sampleID?.components(separatedBy: "#").first }.filter { seen.insert($0).inserted }
    }
    var formalPlotScience: XYCurvesPlotCodec.ScienceParameters {
        XYCurvesPlotCodec.ScienceParameters(
            methodID: tabs.activeTab == .fieldSweep1omega ? "3w_field_sweep_1omega_v1" : "3w_field_sweep_nomega_v1",
            fieldUnit: nil, minGapFraction: minGapFraction, declaredInputs: declaredFormalInputs
        )
    }
}

extension ThreeOmegaWorkspaceStore {
    var openedFormalPlotTarget: FormalPlotReplaceTarget? { get { standardRun.openedFormalPlotTarget } set { standardRun.openedFormalPlotTarget = newValue } }
    var isSavingFormalPlot: Bool { get { standardRun.isSavingFormalPlot } set { standardRun.isSavingFormalPlot = newValue } }
    var pendingFormalPlotSave: (fingerprint: String, operationID: String)? { get { standardRun.pendingFormalPlotSave } set { standardRun.pendingFormalPlotSave = newValue } }
}
