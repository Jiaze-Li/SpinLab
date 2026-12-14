import Foundation
import SpinLabDomain

/// Page-independent RSM analysis: one loaded scan + explicit view and display settings -> heatmap.
///
/// The one entry for "which numbers go on the RSM heatmap". Analyze, restyle and pack restore in the
/// Workbench all call it, and a later headless caller calls the same functions, so the heatmap is the
/// same whoever asks (#455). It reads no page state and no file: the caller loads the scan and passes
/// every setting in. Display settings only change labels, colour mapping and styling, never the grid.
enum RSMPlotComputation {

    struct DisplayInput: Sendable {
        /// Display state with the title already resolved (template tokens applied).
        var displayState: HeatmapTabRenderState
        var globalPlotDefaults: [String: String]
        var workflowID: String

        init(
            displayState: HeatmapTabRenderState,
            globalPlotDefaults: [String: String] = [:],
            workflowID: String = WorkflowKey.rsm.rawValue
        ) {
            self.displayState = displayState
            self.globalPlotDefaults = globalPlotDefaults
            self.workflowID = workflowID
        }
    }

    struct Candidate: Sendable {
        let dataset: CanonicalRSMDataset
        /// The view actually drawn (may differ from the requested one when `adaptView` is set).
        let view: RSMView
        let payload: HeatmapPlotPayload
        let display: DisplayInput
        let imageData: Data
        let pdfData: Data
        let layout: HeatmapPlotLayout
    }

    /// Interprets the scan, picks the view and draws it.
    /// With `adaptView`, a requested view that the scan's fixed axis does not allow is replaced by the
    /// scan's recommended view (fresh analysis); without it the requested view is kept (pack restore).
    static func run(
        measurement: LoadedMeasurement,
        title: String,
        sourceRef: String,
        requestedView: RSMView,
        adaptView: Bool,
        display: DisplayInput
    ) throws -> Candidate {
        let dataset = RSMDataParser.interpret(measurement, title: title, sourceRef: sourceRef)
        let view = adaptView && !dataset.isViewCompatible(requestedView) ? dataset.recommendedView : requestedView
        return try renderCandidate(dataset: dataset, view: view, title: title, display: display)
    }

    /// Draws an already interpreted scan (display-only changes reuse the dataset) and returns a
    /// complete Candidate ready for display or formal Plot encoding.
    static func renderCandidate(
        dataset: CanonicalRSMDataset, view: RSMView, title: String, display: DisplayInput
    ) throws -> Candidate {
        let builtPayload = try payload(dataset: dataset, view: view, title: title, display: display)
        let state = display.displayState
        let output = try HeatmapRenderPipeline.render(.init(
            payload: builtPayload,
            colorScaleMode: state.colorScaleMode,
            zDomainState: state.zDomainState,
            chartStyle: WorkbenchChartStyle.from(styleParams: display.globalPlotDefaults),
            showColorbar: state.showColorbar,
            showTitle: state.showTitle,
            xTickCount: state.xTickCount,
            yTickCount: state.yTickCount,
            interpolationMode: state.interpolationMode
        ))
        return Candidate(
            dataset: dataset, view: view, payload: builtPayload, display: display,
            imageData: output.imageData, pdfData: output.pdfData, layout: output.layout
        )
    }

    /// Draws an already interpreted scan (display-only changes reuse the dataset).
    static func render(
        dataset: CanonicalRSMDataset, view: RSMView, title: String, display: DisplayInput
    ) throws -> HeatmapRenderPipeline.Output {
        let builtPayload = try payload(dataset: dataset, view: view, title: title, display: display)
        let state = display.displayState
        return try HeatmapRenderPipeline.render(.init(
            payload: builtPayload,
            colorScaleMode: state.colorScaleMode,
            zDomainState: state.zDomainState,
            chartStyle: WorkbenchChartStyle.from(styleParams: display.globalPlotDefaults),
            showColorbar: state.showColorbar,
            showTitle: state.showTitle,
            xTickCount: state.xTickCount,
            yTickCount: state.yTickCount,
            interpolationMode: state.interpolationMode
        ))
    }

    /// The heatmap data for one view, with the user's label and colormap overrides applied.
    static func payload(
        dataset: CanonicalRSMDataset, view: RSMView, title: String, display: DisplayInput
    ) throws -> HeatmapPlotPayload {
        let state = display.displayState
        let zLabel = state.zLabelOverride.isEmpty
            ? publicationZLabel(for: dataset.detectorColumnName)
            : state.zLabelOverride
        var payload = try RSMHeatmapPayloadBuilder.build(
            from: dataset,
            options: .init(
                workflowID: display.workflowID,
                view: view,
                title: state.titleOverride.isEmpty ? title : state.titleOverride,
                zLabel: zLabel
            )
        )
        if !state.xLabelOverride.isEmpty { payload.xLabel = state.xLabelOverride }
        if !state.yLabelOverride.isEmpty { payload.yLabel = state.yLabelOverride }
        // Precedence: display override > the RSM builder's default (rsmTurbo) > workflow default >
        // viridis (applied later in HeatmapRenderer). A nil override must not replace the builder's default.
        if let colormapOverride = state.colormapKey { payload.colormapKey = colormapOverride }
        return payload
    }

    /// Default z-axis label for a raw detector column name: "Detector" and empty map to the
    /// publication intensity label; every other name is kept as it is.
    static func publicationZLabel(for detectorColumnName: String) -> String {
        let lower = detectorColumnName.lowercased()
        if lower == "detector" || lower.isEmpty {
            return WorkbenchPlotDisplayVocabulary.plotLabel(for: .diffractionIntensity)
        }
        return detectorColumnName
    }
}
