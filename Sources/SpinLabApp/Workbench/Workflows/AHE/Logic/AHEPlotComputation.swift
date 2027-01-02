import Foundation
import SpinLabDomain

/// Page-independent AHE analysis: selected channels + explicit inputs -> metrics, result verdicts and plot.
///
/// The one entry for "what an AHE run computes". The Workbench calls it for Analyze, restyle and pack
/// restore; a later headless caller calls the same functions, so the numbers are the same whoever
/// asks (#455). It reads no page state: library values, sample labels, the standard-input resolver,
/// title, series order, hidden curves and gap come in as parameters. Display state (axis overrides,
/// styling, legend) stays with the caller.
enum AHEPlotComputation {

    typealias StandardInputResolver = IngestAHESelectionsUseCase.StandardInputResolver
    typealias BackgroundCorrector = @Sendable ([WorkbenchPlotSeries]) -> [WorkbenchPlotSeries]
    typealias MetricExtractor = @Sendable ([WorkbenchPlotSeries]) -> Result<[String: AHEExtractedMetric], AHEMetricExtractionError>

    /// Everything one Analyze computes before the plot is drawn.
    struct Analysis: Sendable {
        let ingestion: AHEIngestionResult
        /// Single immutable background-corrected pass shared by metrics, verdicts and plotting.
        let correctedSeries: [WorkbenchPlotSeries]
        let resolvedInputs: [String: AHEResolvedInput]
        /// Sample keys that kept at least one series, in series order.
        let sampleKeys: [String]
        let conditionsBySampleKey: [String: [String: String]]
        let sampleLabelsBySampleKey: [String: String]
        /// Hc and R_AHE per sample, from the background-corrected series.
        let metrics: [String: AHEExtractedMetric]
        /// Non-nil when metric extraction failed (partially or completely); curves remain plottable.
        let metricFailureReason: String?
        /// Whether each sample's metrics may become Sample Result candidates.
        let candidateVerdicts: [String: AHECandidateAvailability]
    }

    // MARK: - Science

    /// Reads the selected channels, removes the ordinary-Hall background, extracts Hc and R_AHE per
    /// sample and decides which samples may give Sample Result candidates.
    static func analyze(
        selections: [AHEPlotSelectionItem],
        numericDisplayBySample: [String: [String: String]] = [:],
        sampleLabelsBySampleKey: [String: String] = [:],
        resolveStandardInput: StandardInputResolver? = nil,
        correctBackground: BackgroundCorrector = { AHEBackgroundCorrectionUseCase().correctedSeries($0) },
        extractMetrics: MetricExtractor? = nil
    ) throws -> Analysis {
        let (ingestion, resolvedInputs) = try IngestAHESelectionsUseCase().executeResolvingInputs(
            selections: selections,
            numericDisplayBySample: numericDisplayBySample,
            resolveStandardInput: resolveStandardInput
        )
        var seenSamples = Set<String>()
        let sampleKeys = ingestion.series.compactMap { series -> String? in
            guard let key = series.sampleID, seenSamples.insert(key).inserted else { return nil }
            return key
        }
        var selectionByIdentity: [String: AHEPlotSelectionItem] = [:]
        for selection in selections {
            selectionByIdentity[BuildAHEResultCandidatesUseCase.seriesIdentityKey(for: selection)] = selection
        }
        var conditions: [String: [String: String]] = [:]
        for series in ingestion.series {
            guard let sampleKey = series.sampleID, conditions[sampleKey] == nil,
                  let identity = series.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey],
                  let selection = selectionByIdentity[identity] else { continue }
            conditions[sampleKey] = resolvedInputs[selection.inputKey]?.conditions ?? selection.conditions
        }
        var labels: [String: String] = [:]
        for key in sampleKeys { labels[key] = sampleLabelsBySampleKey[key] ?? "" }
        // Metrics must come from the ordinary-Hall-background-corrected series, never the raw or
        // stacked/display-offset one — see AHEBackgroundCorrectionUseCase and BuildAHEPlotPayloadUseCase.
        let correctedSeries = correctBackground(ingestion.series)
        let metrics: [String: AHEExtractedMetric]
        let metricFailureReason: String?
        if let extractMetrics {
            switch extractMetrics(correctedSeries) {
            case .success(let extracted):
                metrics = extracted
                metricFailureReason = nil
            case .failure(let error):
                metrics = [:]
                metricFailureReason = metricErrorDescription(error)
            }
        } else {
            let partial = ExtractAHEMetricsUseCase.extractPartialMetricsPerSeries(from: correctedSeries)
            metrics = partial.metrics
            var warnings: [String] = []
            if !partial.failedLabels.isEmpty {
                warnings.append(metricErrorDescription(.unparseableLabels(partial.failedLabels)))
            }
            if !partial.insufficient.isEmpty {
                warnings.append("Hc and R_AHE require at least two paired points: \(partial.insufficient.joined(separator: ", "))")
            }
            metricFailureReason = warnings.isEmpty ? nil : warnings.joined(separator: ". ")
        }
        var verdicts = BuildAHEResultCandidatesUseCase().execute(
            selections: selections,
            correctedSeries: correctedSeries,
            metrics: metrics,
            resolvedInputs: resolvedInputs
        )
        if let metricFailureReason {
            for key in sampleKeys where metrics[key] == nil {
                verdicts[key] = .unavailable(reason: metricFailureReason)
            }
        }
        return Analysis(
            ingestion: ingestion,
            correctedSeries: correctedSeries,
            resolvedInputs: resolvedInputs,
            sampleKeys: sampleKeys,
            conditionsBySampleKey: conditions,
            sampleLabelsBySampleKey: labels,
            metrics: metrics,
            metricFailureReason: metricFailureReason,
            candidateVerdicts: verdicts
        )
    }

    private static func metricErrorDescription(_ error: AHEMetricExtractionError) -> String {
        switch error {
        case .unparseableLabels(let labels):
            return "Metric extraction failed for unparseable label(s): \(labels.joined(separator: ", "))."
        }
    }

    // MARK: - Title

    /// Title tokens of the first sample (by key): its label, numeric template values and test temperature.
    static func titleTokens(
        sampleKeys: [String],
        sampleLabelsByKey: [String: String],
        numericDisplayByKey: [String: [String: String]],
        conditionsByKey: [String: [String: String]]
    ) -> [String: String] {
        guard let sampleKey = sampleKeys.sorted().first else { return [:] }
        var tokens: [String: String] = ["sample": sampleLabelsByKey[sampleKey] ?? ""]
        for (key, value) in numericDisplayByKey[sampleKey] ?? [:] { tokens[key] = value }
        if let testTemp = conditionsByKey[sampleKey]?["temperature"], !testTemp.isEmpty {
            tokens["测试温度"] = testTemp
        }
        return tokens
    }

    /// The plot title: the override when set, otherwise the template filled with the tokens and tab "AHE".
    static func title(template: String, titleOverride: String, tokens: [String: String]) -> String {
        if !titleOverride.isEmpty { return titleOverride }
        var tokens = tokens
        tokens["tab"] = "AHE"
        return WorkbenchTitleResolver.resolve(template: template, tokens: tokens)
    }

    // MARK: - Plot data

    /// The workflow id written into AHE charts: upper case, unlike `WorkflowKey.ahe`, as in every stored
    /// chart manifest.
    static let chartWorkflowID = "AHE"

    /// The manifest and the stacked, visible-only display payload.
    static func payloads(
        ingestion: AHEIngestionResult,
        title: String,
        seriesOrder: [String]? = nil,
        hiddenSeriesKeys: [String] = [],
        minGapFraction: Double = 0.3,
        displayUnits: [WorkbenchPhysicalQuantity: String] = [:],
        correctedSeries: [WorkbenchPlotSeries]? = nil
    ) -> AHEPlotPayloads {
        BuildAHEPlotPayloadUseCase().executePayloads(
            ingestion: ingestion,
            title: title,
            styleParams: [:],
            seriesOrder: seriesOrder,
            hiddenSeriesKeys: hiddenSeriesKeys,
            minGapFraction: minGapFraction,
            displayUnits: displayUnits,
            correctedSeries: correctedSeries
        )
    }
}
