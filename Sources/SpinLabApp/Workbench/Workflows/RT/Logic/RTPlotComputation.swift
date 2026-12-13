import Foundation
import SpinLabDomain

/// Page-independent RT analysis: selected files or standard Datasets + explicit settings -> curves and plot data.
///
/// The one entry for "which RT curves are read and how they go on the RT plot". The Workbench calls it
/// for Analyze, restyle and pack restore; a later headless caller calls the same functions, so the
/// plot data is the same whoever asks (#455). It reads no page state and no file path of its own:
/// every input is a parameter, and standard Datasets are read through `resolveStandard`.
/// Display state (hidden curves, axis overrides, styling) stays with the caller.
enum RTPlotComputation {

    /// Reads one standard Dataset (the Library-side seam).
    typealias StandardResolver = AnalyzeRTWorkflowUseCase.StandardResolver

    /// The plot settings that change which numbers and title go on the RT plot.
    struct PlotInput: Sendable, Equatable {
        var workflowID: String = WorkflowKey.rt.rawValue
        var titleTemplate: String = "#tab #device #sample"
        var titleTokens: [String: String] = [:]
        var displayUnits: [WorkbenchPhysicalQuantity: String] = [:]
    }

    // MARK: - Science

    /// Reads every selected hit: a measurement file gives one result, a standard Dataset one per channel.
    static func analyze(
        hits: [WorkflowMeasurementSearchHit],
        workflowID: String,
        numericDisplayBySample: [String: [String: String]] = [:],
        resolveStandard: StandardResolver
    ) -> [RTAnalysisResult] {
        let useCase = AnalyzeRTWorkflowUseCase()
        return hits.flatMap { hit -> [RTAnalysisResult] in
            let numeric = numericDisplayBySample[hit.sampleKey] ?? [:]
            guard hit.inputRef != nil else {
                return [useCase.execute(hit: hit, workflowID: workflowID, numericDisplay: numeric)]
            }
            return useCase.executeStandard(hit: hit, workflowID: workflowID, numericDisplay: numeric, resolve: resolveStandard)
        }
    }

    /// The results that have a curve to draw.
    static func plottable(_ results: [RTAnalysisResult]) -> [RTAnalysisResult] {
        results.filter { !$0.temperatureK.isEmpty && !$0.rxx.isEmpty }
    }

    // MARK: - Title

    /// The test conditions of a hit: a standard file's come from what was just read, not from the search hit.
    static func conditions(for hit: WorkflowMeasurementSearchHit, in results: [RTAnalysisResult]) -> [String: String] {
        hit.inputRef == nil ? hit.conditions : results.first { $0.sidecarPath == hit.id }?.conditions ?? [:]
    }

    /// Title tokens for a hit: its sample, its numeric template values and its test temperature.
    static func titleTokens(
        hit: WorkflowMeasurementSearchHit, numericDisplay: [String: String], conditions: [String: String]
    ) -> [String: String] {
        var tokens: [String: String] = ["sample": hit.sampleBatchAndSubstrate]
        for (key, value) in numericDisplay { tokens[key] = value }
        if let testTemp = conditions["temperature"], !testTemp.isEmpty { tokens["测试温度"] = testTemp }
        return tokens
    }

    // MARK: - Plot data

    /// The RT plot data: the manifest (plain-text labels, recorded with the plot) and the display copy
    /// (math-markup labels, drawn). Nil when no result has a curve.
    static func payloads(results: [RTAnalysisResult], plot: PlotInput) -> RTPlotRenderer.RTPayloads? {
        var renderer = RTPlotRenderer()
        renderer.workflowID = plot.workflowID
        renderer.titleTemplate = plot.titleTemplate
        renderer.titleTokens = plot.titleTokens
        renderer.displayUnits = plot.displayUnits
        return renderer.makePayloads(results: results)
    }
}
