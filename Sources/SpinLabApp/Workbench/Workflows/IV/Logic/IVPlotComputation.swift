import Foundation
import SpinLabDomain

/// Page-independent IV analysis: selected sweeps + explicit settings -> plot data per tab.
///
/// The one entry for "which numbers go on which IV plot". The Workbench calls it for Analyze,
/// restyle and pack restore; a later headless caller calls the same functions, so the plot data is
/// the same whoever asks (#455). It reads no page state: channel components, current basis, fit,
/// angular plot, gap and title come in as `Settings`, series order and hidden curves as parameters.
/// Display state (axis overrides, styling, legend) stays with the caller.
enum IVPlotComputation {

    /// The analysis and title settings that change which numbers go on the plots.
    struct Settings: Sendable, Equatable {
        var workflowID: String = WorkflowKey.iv.rawValue
        var ch1Component: IVSignalComponent = .x
        var ch2Component: IVSignalComponent = .x
        var xCurrentBasis: IVCurrentBasis = .peak
        var fitMode: PowerLawFitMode = .none
        var zeroAtCurrentOrigin: Bool = false
        var angularPlotEnabled: Bool = false
        var angularFitMode: AngularFitMode = .none
        var angularFitFold: Int = 1
        /// The Gap input: net gap between stacked curves = max peak-to-peak × Gap; 0 = not stacked.
        var minGapFraction: Double = 0
        var titleTemplate: String = "#tab #device #sample"
        var titleTokens: [String: String] = [:]
        var displayUnits: [WorkbenchPhysicalQuantity: String] = [:]
    }

    // MARK: - Science

    /// Parses the selected IV files and detects which channel component carries the signal.
    static func ingest(
        hits: [WorkflowMeasurementSearchHit], numericDisplayBySample: [String: [String: String]] = [:]
    ) -> IVIngestionResult {
        IngestIVSelectionsUseCase().execute(hits: hits, numericDisplayBySample: numericDisplayBySample)
    }

    /// Title tokens for a hit: its sample, its numeric template values and its test temperature.
    static func titleTokens(hit: WorkflowMeasurementSearchHit, numericDisplay: [String: String]) -> [String: String] {
        var tokens: [String: String] = ["sample": hit.sampleBatchAndSubstrate]
        for (key, value) in numericDisplay { tokens[key] = value }
        if let testTemp = hit.conditions["temperature"], !testTemp.isEmpty { tokens["测试温度"] = testTemp }
        return tokens
    }

    // MARK: - Plot data

    /// The manifest and the stacked, visible-only display payload for one tab. Nil when there is
    /// nothing to plot.
    static func plotData(
        _ tab: IVWorkbenchTab,
        ingestion: IVIngestionResult,
        settings: Settings,
        seriesOrder: [String]? = nil,
        hiddenSeriesKeys: [String] = []
    ) -> IVPlotRenderer.StackedIVPayloads? {
        var renderer = renderer(settings, seriesOrder: seriesOrder)
        switch tab {
        case .voltage:
            return renderer.makeFirstHarmonicPayloads(
                sweeps: ingestion.sweeps, device: ingestion.device, hiddenSeriesKeys: hiddenSeriesKeys
            )
        case .resistance:
            return renderer.makeSecondHarmonicPayloads(
                sweeps: ingestion.sweeps, device: ingestion.device, hiddenSeriesKeys: hiddenSeriesKeys
            )
        }
    }

    /// Zero at I=0 aligns curves at their extrapolated zero-current origin; stacking offsets would
    /// hide that alignment, so the gap is 0 while it is on. The stored Gap is not changed.
    static func effectiveGap(_ settings: Settings) -> Double {
        settings.zeroAtCurrentOrigin ? 0 : settings.minGapFraction
    }

    private static func renderer(_ settings: Settings, seriesOrder: [String]?) -> IVPlotRenderer {
        var renderer = IVPlotRenderer()
        renderer.workflowID = settings.workflowID
        renderer.titleTemplate = settings.titleTemplate
        renderer.titleTokens = settings.titleTokens
        renderer.seriesOrder = seriesOrder
        renderer.ch1Component = settings.ch1Component
        renderer.ch2Component = settings.ch2Component
        renderer.xCurrentBasis = settings.xCurrentBasis
        renderer.fitMode = settings.fitMode
        renderer.zeroAtCurrentOrigin = settings.zeroAtCurrentOrigin
        renderer.angularPlotEnabled = settings.angularPlotEnabled
        renderer.angularFitMode = settings.angularFitMode
        renderer.angularFitFold = settings.angularFitFold
        renderer.minGapFraction = effectiveGap(settings)
        renderer.displayUnits = settings.displayUnits
        return renderer
    }
}
