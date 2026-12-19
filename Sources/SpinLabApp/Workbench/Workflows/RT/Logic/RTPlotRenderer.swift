import Foundation
import SpinLabDomain

// MARK: - RTPlotRenderer
//
// Converts [RTAnalysisResult] into a WorkbenchPlotPayload (one series per result)
// and renders it to PNG Data + WorkbenchPlotLayout using WorkbenchRenderPipeline.
//
// Caller is responsible for applying TabRenderState overrides via
// TabRenderManager.buildPipelineInput() before calling WorkbenchRenderPipeline.render().

struct RTPlotRenderer {

    var workflowID: String = WorkflowKey.rt.rawValue
    var titleTemplate: String = "#tab #device #sample"
    var titleTokens: [String: String] = [:]
    var displayUnits: [WorkbenchPhysicalQuantity: String] = [:]

    struct RTPayloads {
        let manifestPayload: WorkbenchPlotPayload
        let displayPayload: WorkbenchPlotPayload
    }

    // MARK: - Payload construction

    /// Builds the manifest-facing WorkbenchPlotPayload (plain-text axis labels) from
    /// non-empty RT results. Returns nil when all results are empty (nothing to plot).
    func makePayload(results: [RTAnalysisResult]) -> WorkbenchPlotPayload? {
        makePayloads(results: results)?.manifestPayload
    }

    /// Builds both the manifest payload (plain-text axis labels, for persistence/run-trace)
    /// and the display payload (math-markup axis labels, for the rendered chart) from
    /// non-empty RT results. Returns nil when all results are empty (nothing to plot).
    func makePayloads(results: [RTAnalysisResult]) -> RTPayloads? {
        let nonEmpty = results.filter { !$0.temperatureK.isEmpty && !$0.rxx.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }

        let device = nonEmpty.first?.device ?? ""
        let title = _resolveTitle(device: device)

        let xUnit = displayUnits[.temperature]
        let yUnit = displayUnits[.rxx]
        let series: [WorkbenchPlotSeries] = nonEmpty.map { result in
            // Two confirmed channels of one Dataset are two curves.
            let stableSemanticID = result.standardInput.map { "\($0.datasetID)#\($0.channelID)" }
                ?? WorkbenchSeriesIdentityMetadata.stableSemanticID(
                    sourceRef: result.sourceFilePath,
                    sampleID: result.sampleID ?? result.sampleKey,
                    fallback: result.channelID
                ) ?? result.sourceFilePath
            return WorkbenchPlotSeries(
                label: _seriesLabel(result),
                x: WorkbenchDisplayUnitSettings.convert(result.temperatureK, for: .temperature, to: xUnit),
                y: WorkbenchDisplayUnitSettings.convert(result.rxx, for: .rxx, to: yUnit),
                sourceRef: result.sourceFilePath,
                sampleID: result.sampleID ?? result.sampleKey,
                metadata: WorkbenchSeriesIdentityMetadata.metadata(
                    base: result.sampleMetadata ?? [:],
                    seriesIdentityKey: WorkbenchSeriesIdentityMetadata.seriesIdentityKey(
                        workflowID: workflowID,
                        tabKey: WorkbenchPlotSeriesIdentityTabKey.threeOmegaRT,
                        seriesRole: "series",
                        stableSemanticID: stableSemanticID
                    ),
                    sourceHitID: result.sidecarPath
                )
            )
        }

        var semanticParams: [String: String] = ["tabKey": RTWorkbenchTab.rtCurve.stableKey]
        if !device.isEmpty { semanticParams["device"] = device }

        let manifestPayload = WorkbenchPlotPayload(
            workflowID: workflowID,
            workflowDisplayName: "RT",
            title: title,
            axisMapping: WorkbenchAxisMapping(
                xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .temperature, displayUnit: xUnit),
                yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .rxx, displayUnit: yUnit)
            ),
            series: series,
            semanticParams: semanticParams
        )
        let displayPayload = WorkbenchPlotPayload(
            workflowID: workflowID,
            workflowDisplayName: "RT",
            title: title,
            axisMapping: WorkbenchAxisMapping(
                xField: WorkbenchPlotDisplayVocabulary.plotLabel(for: .temperature, displayUnit: xUnit),
                yField: WorkbenchPlotDisplayVocabulary.plotLabel(for: .rxx, displayUnit: yUnit)
            ),
            series: series,
            semanticParams: semanticParams
        )
        return RTPayloads(manifestPayload: manifestPayload, displayPayload: displayPayload)
    }

    // MARK: - Stored formal Plot

    /// The workflow identity written into a formal RT Plot.
    static let formalWorkflowID = "rt"

    /// Redraws a stored RT figure from its curves alone (no Dataset needed): used for PDF export.
    @MainActor
    static func renderStored(_ stored: XYCurvesPlotCodec.StoredPlot, styleDefaults: [String: String]) throws -> WorkbenchRenderPipeline.Output {
        let m = stored.manifest
        let payload = WorkbenchPlotPayload(
            workflowID: formalWorkflowID, workflowDisplayName: "RT", title: m.resolvedTitle,
            axisMapping: WorkbenchAxisMapping(
                xField: WorkbenchPlotDisplayVocabulary.plotLabel(for: .temperature),
                yField: WorkbenchPlotDisplayVocabulary.plotLabel(for: .rxx)
            ),
            series: stored.series, semanticParams: ["tabKey": RTWorkbenchTab.rtCurve.stableKey]
        )
        let tabs = TabRenderManager<RTWorkbenchTab>(defaultTab: .rtCurve, showPlotGrid: m.showPlotGrid)
        tabs.chartStyleOverrides = m.chartStyleOverrides
        tabs.legendAnchor = m.redrawLegendAnchor
        tabs.restoreStates([RTWorkbenchTab.rtCurve.stableKey: m.display], keepTitles: true) { key in
            RTWorkbenchTab.allCases.first { $0.stableKey == key }
        }
        let input = tabs.buildPipelineInput(
            payload: payload, globalPlotDefaults: m.globalPlotDefaults.isEmpty ? styleDefaults : m.globalPlotDefaults, for: .rtCurve
        )
        return try WorkbenchRenderPipeline.render(input)
    }

    // MARK: - Private helpers

    private func _seriesLabel(_ result: RTAnalysisResult) -> String {
        let base = result.sampleID ?? result.sampleKey
        if let ch = result.channelID, !ch.isEmpty, ch != measurementFileChannelID {
            return "\(base) (\(ch))"
        }
        return base
    }

    private func _resolveTitle(device: String) -> String {
        var tokens = titleTokens
        tokens["tab"] = "RT"
        if !device.isEmpty { tokens["device"] = device }
        return WorkbenchTitleResolver.resolve(template: titleTemplate, tokens: tokens)
    }
}
