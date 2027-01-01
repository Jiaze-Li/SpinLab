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
