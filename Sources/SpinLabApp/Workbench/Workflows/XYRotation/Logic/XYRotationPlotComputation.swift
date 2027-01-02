import Foundation
import SpinLabDomain

/// Page-independent XY rotation analysis: selected angle sweeps + explicit settings -> plot data per tab.
///
/// The one entry for "which numbers go on which XY rotation plot". The Workbench calls it for Analyze,
/// restyle and pack restore; a later headless caller calls the same functions, so the plot data is
/// the same whoever asks (#455). It reads no page state: stacking gap, baseline, detrend, φ offsets and
/// title come in as `Settings`, series order and hidden curves as parameters. Display state (axis
/// overrides, styling, legend) stays with the caller.
enum XYRotationPlotComputation {

    /// The analysis and title settings that change which numbers go on the plots.
    struct Settings: Sendable, Equatable {
        var workflowID: String = WorkflowKey.xyRotation.rawValue
        /// Net gap between stacked curves = max peak-to-peak × gap; 0 = not stacked.
        var minGapFraction: Double = 0.3
        var centerBaseline: Bool = false
        var linearDetrend: Bool = false
        var phiOffsetOverrides: [String: Double] = [:]
        var titleTemplate: String = "#tab #device #sample"
        var titleTokens: [String: String] = [:]
        var displayUnits: [WorkbenchPhysicalQuantity: String] = [:]
    }

    /// One plot's data: the manifest (recorded with the plot), the stacked, visible-only copy that is
    /// drawn, planner warnings, and the base render options (height for the sweep count, 0–360° axis).
    struct PlotData: Sendable {
        let manifestPayload: WorkbenchPlotPayload
        let displayPayload: WorkbenchPlotPayload
        let warnings: [String]
        let baseOptions: WorkbenchChartRenderer.Options
    }

    /// Combined vertical dual-panel plot data (`R_xx` above optional `R_xy`).
    struct CombinedPlotData: Sendable {
        let rxx: PlotData
        let rxy: PlotData?
    }

    // MARK: - Science

    /// Parses the selected angle-sweep files of one device.
    static func ingest(
        hits: [WorkflowMeasurementSearchHit], rootPath: String = "", numericDisplayBySample: [String: [String: String]] = [:]
    ) -> XYRotationIngestionResult {
        IngestXYRotationSelectionsUseCase().execute(hits: hits, rootPath: rootPath, numericDisplayBySample: numericDisplayBySample)
    }

    /// Title tokens for a hit: its sample, its numeric template values and its test temperature.
    static func titleTokens(hit: WorkflowMeasurementSearchHit, numericDisplay: [String: String]) -> [String: String] {
        WorkbenchTitleResolver.tokens(hit: hit, numericDisplay: numericDisplay)
    }

    // MARK: - Plot data

    /// Combined `R_xx` + optional `R_xy` plot data for a redraw. Nil when `R_xx` has nothing to plot.
    static func combinedPlotData(
        ingestion: XYRotationIngestionResult,
        settings: Settings,
        rxxSeriesOrder: [String]? = nil,
        rxxHiddenSeriesKeys: [String] = [],
        rxySeriesOrder: [String]? = nil,
        rxyHiddenSeriesKeys: [String] = []
    ) -> CombinedPlotData? {
        guard let rxx = plotData(
            .rxxVsPhi, ingestion: ingestion, settings: settings,
            seriesOrder: rxxSeriesOrder, hiddenSeriesKeys: rxxHiddenSeriesKeys
        ) else { return nil }
        let rxy = plotData(
            .rxyVsPhi, ingestion: ingestion, settings: settings,
            seriesOrder: rxySeriesOrder, hiddenSeriesKeys: rxyHiddenSeriesKeys
        )
        return CombinedPlotData(rxx: rxx, rxy: rxy)
    }

    /// Plot data for a redraw. Nil when the tab has nothing to plot.
    static func plotData(
        _ tab: XYRotationWorkbenchTab,
        ingestion: XYRotationIngestionResult,
        settings: Settings,
        seriesOrder: [String]? = nil,
        hiddenSeriesKeys: [String] = []
    ) -> PlotData? {
        let renderer = renderer(settings)
        let sweeps = ingestion.sweeps
        let device = ingestion.device
        switch tab {
        case .combined, .rxxVsPhi:
            guard let manifest = renderer.makeRxxVsPhiPayload(sweeps: sweeps, device: device, seriesOrder: seriesOrder),
                  let display = renderer.makeRxxVsPhiDisplayPayload(
                      sweeps: sweeps, device: device, seriesOrder: seriesOrder, hiddenSeriesKeys: hiddenSeriesKeys
                  ) else { return nil }
            return PlotData(
                manifestPayload: manifest, displayPayload: display.payload, warnings: display.warnings,
                baseOptions: XYRotationPlotRenderer.stackedOptions(sweepCount: sweeps.count)
            )
        case .rxyVsPhi:
            guard let manifest = renderer.makeRxyVsPhiPayload(sweeps: sweeps, device: device, seriesOrder: seriesOrder),
                  let display = renderer.makeRxyVsPhiDisplayPayload(
                      sweeps: sweeps, device: device, seriesOrder: seriesOrder, hiddenSeriesKeys: hiddenSeriesKeys
                  ) else { return nil }
            return PlotData(
                manifestPayload: manifest, displayPayload: display.payload, warnings: display.warnings,
                baseOptions: XYRotationPlotRenderer.stackedOptions(sweepCount: sweeps.filter { $0.resistanceXY != nil }.count)
            )
        }
    }

    /// Plot data right after Analyze. The Rxx curves are first put in the carried order (new sweeps
    /// last) and then drawn in that order; the Rxy plot is built as on a redraw.
    static func freshPlotData(
        _ tab: XYRotationWorkbenchTab,
        ingestion: XYRotationIngestionResult,
        settings: Settings,
        seriesOrder: [String]? = nil,
        hiddenSeriesKeys: [String] = []
    ) -> PlotData? {
        guard tab == .rxxVsPhi || tab == .combined else {
            return plotData(tab, ingestion: ingestion, settings: settings, seriesOrder: seriesOrder, hiddenSeriesKeys: hiddenSeriesKeys)
        }
        let renderer = renderer(settings)
        let ordered = AlignXYSeriesOrderUseCase.applySeriesOrder(seriesOrder, to: ingestion.sweeps)
        guard let manifest = renderer.makeRxxVsPhiPayload(sweeps: ordered, device: ingestion.device),
              let display = renderer.makeRxxVsPhiDisplayPayload(
                  sweeps: ordered, device: ingestion.device, hiddenSeriesKeys: hiddenSeriesKeys
              ) else { return nil }
        return PlotData(
            manifestPayload: manifest, displayPayload: display.payload, warnings: display.warnings,
            baseOptions: XYRotationPlotRenderer.stackedOptions(sweepCount: ordered.count)
        )
    }

    private static func renderer(_ settings: Settings) -> XYRotationPlotRenderer {
        var renderer = XYRotationPlotRenderer()
        renderer.workflowID = settings.workflowID
        renderer.minGapFraction = settings.minGapFraction
        renderer.centerBaseline = settings.centerBaseline
        renderer.linearDetrend = settings.linearDetrend
        renderer.titleTemplate = settings.titleTemplate
        renderer.titleTokens = settings.titleTokens
        renderer.phiOffsetOverrides = settings.phiOffsetOverrides
        renderer.displayUnits = settings.displayUnits
        return renderer
    }
}
