import Foundation
import SpinLabDomain

/// Task 11 P5b: the 3ω field-sweep figures (1ω and nω) and, since #452, the Sample comparison as formal Plots
/// (`xy_curves_plot_v1`). What each records is `ThreeOmegaFormalFigure`'s; the Plot also declares what is not a
/// Dataset (harmonic, the device dimensions, the RT curve) so a change of one makes it out of date (K10).
extension ThreeOmegaWorkspaceStore {

    static let formalWorkflowID = WorkflowKey.threeOmega.rawValue

    /// Redraws a stored field-sweep figure from its curves alone (no Dataset needed): used for PDF export.
    @MainActor
    static func renderStored(_ stored: XYCurvesPlotCodec.StoredPlot, styleDefaults: [String: String]) throws -> WorkbenchRenderPipeline.Output {
        let m = stored.manifest
        let tab = ThreeOmegaFormalFigure.tab(methodID: m.science.methodID)
        let payload: WorkbenchPlotPayload
        if tab == .rahe1omegaVsDevice || tab == .rahe3omegaVsDevice {
            // Comparison points are drawn as they were: scattered, unstacked, in the stored order.
            let series = stored.series.map { curve -> WorkbenchPlotSeries in
                var point = curve
                point.renderMode = .scatter
                point.renderModeLocked = true
                return point
            }
            payload = WorkbenchPlotPayload(
                workflowID: formalWorkflowID, workflowDisplayName: "3w", title: m.resolvedTitle,
                axisMapping: WorkbenchAxisMapping(xField: m.xAxisLabel, yField: m.yAxisLabel), series: series
            )
        } else {
            let plan = SeriesVisualPlanner.plan(
                SeriesVisualPlanningInput(
                    series: stored.series, visualSeriesOrder: m.display.seriesOrder, hiddenSeriesKeys: m.display.hiddenSeriesKeys,
                    stackingPolicy: .uniformGapVertical(gapFraction: m.science.minGapFraction)
                )
            )
            payload = WorkbenchPlotPayload(
                workflowID: formalWorkflowID, workflowDisplayName: "3w", title: m.resolvedTitle,
                axisMapping: WorkbenchAxisMapping(xField: m.xAxisLabel, yField: m.yAxisLabel),
                series: plan.displaySeries, reverseSeriesForLegend: false, seriesReorderable: true
            )
        }
        let tabs = TabRenderManager<ThreeOmegaWorkbenchTab>(defaultTab: tab, showPlotGrid: m.showPlotGrid)
        tabs.chartStyleOverrides = m.chartStyleOverrides
        tabs.legendAnchor = m.redrawLegendAnchor
        tabs.restoreStates([tab.stableKey: m.display], keepTitles: true) { key in ThreeOmegaWorkbenchTab.allCases.first { $0.stableKey == key } }
        return try WorkbenchRenderPipeline.render(
            tabs.buildPipelineInput(payload: payload, globalPlotDefaults: m.globalPlotDefaults.isEmpty ? styleDefaults : m.globalPlotDefaults, for: tab)
        )
    }

    /// nil unless the figure shown is a savable tab made only from standard Datasets.
    var analysisCapture: XYCurvesAnalysisCapture? {
        guard let result = ingestionResult, let payload = tabs.activeManifestPayload else { return nil }
        return ThreeOmegaFormalFigure.capture(
            tabs.activeTab, ingestion: result, manifestPayload: payload, libraryRootPath: lastLibraryRootPath, rt: cachedRTResult
        )
    }

    /// Loads a stored Plot's settings before re-running Analyze on its Datasets; its RT choice is used without asking again.
    func prepareToOpenFormalPlot(manifest: XYCurvesPlotCodec.Manifest, target: FormalPlotReplaceTarget, libraryRootPath: String) {
        lastLibraryRootPath = libraryRootPath
        minGapFraction = manifest.science.minGapFraction
        if let n = manifest.science.declaredInputs?["harmonic"].flatMap(Int.init), n >= 2 { standardRun.harmonic = n }
        tabs.showPlotGrid = manifest.showPlotGrid
        tabs.legendAnchor = manifest.legendAnchor
        tabs.chartStyleOverrides = manifest.chartStyleOverrides
        let tab = ThreeOmegaFormalFigure.tab(methodID: manifest.science.methodID)
        if let view = manifest.science.declaredInputs?["comparison.view"].flatMap(ThreeOmegaSampleComparison.View.init(rawValue:)) {
            comparisonView = view
        }
        if let method = manifest.science.declaredInputs?["comparison.method"].flatMap(ThreeOmegaV3Method.init(rawValue:)) {
            if tab == .rahe1omegaVsDevice { rahe1omegaVsDeviceMethod = method }
            if tab == .rahe3omegaVsDevice { rahe3omegaVsDeviceMethod = method }
        }
        tabs.activeTab = tab
        tabs.restoreStates([tab.stableKey: manifest.display], keepTitles: true) { key in ThreeOmegaWorkbenchTab.allCases.first { $0.stableKey == key } }
        if let id = manifest.science.declaredInputs?["rt.dataset"] { standardRun.restoredRTDatasetID = id }
        standardRun.focusedDevice = manifest.science.declaredInputs?["focusedDevice"]
        selectedRTHit = nil; cachedRTResult = nil
        standardRun.openedFormalPlotTarget = target
    }
}

extension ThreeOmegaWorkspaceStore: XYCurvesFormalPlotHost {
    var isFigureOutOfDate: Bool { isAnalyzing || isRefreshingTransportDerivedPlots || isAnalyzingRT }
    var formalPlotWorkflowID: String { Self.formalWorkflowID }
    var formalPlotWorkflowLabel: String { "3ω" }
    var formalPlotVariantKey: String? { "\(ThreeOmegaFormalFigure.methodID(tabs.activeTab))|harmonic=\(shownHarmonic)" }
    var formalPlotSampleNames: [String] {
        var seen = Set<String>()
        return (ingestionResult?.fieldSweeps ?? []).compactMap { $0.sampleID?.components(separatedBy: "#").first }.filter { seen.insert($0).inserted }
    }
    var formalPlotScience: XYCurvesPlotCodec.ScienceParameters {
        XYCurvesPlotCodec.ScienceParameters(
            methodID: ThreeOmegaFormalFigure.methodID(tabs.activeTab), fieldUnit: nil, minGapFraction: minGapFraction,
            declaredInputs: ThreeOmegaFormalFigure.declaredInputs(
                tabs.activeTab, harmonic: shownHarmonic, ingestion: ingestionResult, deviceTables: deviceTables.bySample,
                rt: cachedRTResult, focusKey: standardPlan?.focusKey, methods: computationMethods
            )
        )
    }
}

extension ThreeOmegaWorkspaceStore {
    var openedFormalPlotTarget: FormalPlotReplaceTarget? { get { standardRun.openedFormalPlotTarget } set { standardRun.openedFormalPlotTarget = newValue } }
    var isSavingFormalPlot: Bool { get { standardRun.isSavingFormalPlot } set { standardRun.isSavingFormalPlot = newValue } }
    var pendingFormalPlotSave: (fingerprint: String, operationID: String)? { get { standardRun.pendingFormalPlotSave } set { standardRun.pendingFormalPlotSave = newValue } }
}
