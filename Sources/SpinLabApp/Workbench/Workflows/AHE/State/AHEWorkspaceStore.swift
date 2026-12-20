import CoreGraphics
import Foundation
import Observation
import SpinLabCore
import SpinLabDomain

/// Isolated state and actions for the AHE workflow workspace.
///
/// Owned by `WorkbenchFeatureStore`. AHE views bind directly to this store
/// for all selection, plot, and artifact state. No AHE-specific state
/// remains in `WorkbenchFeatureStore` after V3.3.3. What a run computes (metrics, verdicts, plot
/// data) comes from `AHEPlotComputation`; this store keeps display state and results.
@MainActor
@Observable
final class AHEWorkspaceStore: WorkbenchSaveCoordinating {

    // MARK: - Selection bridge (pack serialization only)

    /// Injected by WorkbenchFeatureStore; typed protocol reference to WorkbenchSelectionRuntime.
    @ObservationIgnored weak var selectionReading: (any SelectionReading)?

    // MARK: - Plot output

    private(set) var isPlotRendering: Bool = false
    var plotMessage: String?
    @ObservationIgnored var packRestoreErrorMessage: String? = nil
    var currentRunTrace: WorkbenchRunTraceProjection?

    // MARK: - Persistence outcome

    /// Set after each `persistToLibrary()` call.
    /// Nil when no persist has occurred or after `clearPlot()`.
    private(set) var persistenceOutcome: PersistenceOutcome? = nil

    /// Incremented every time a persist completes (success or partial).
    /// Use this for `onChange` observation — avoids requiring `PersistenceOutcome: Equatable`.
    private(set) var persistCount: Int = 0

    /// Save-to-library status message. Written only by `persistToLibrary()`.
    /// Cleared on `clearPlot()` and at analysis start.
    /// Preferred over `plotMessage` (analysis status) for save status display.
    var saveMessage: String?

    // MARK: - Pre-persist metric override (V3.4.1)

    /// A pending manual correction the user has entered before clicking "Save to Library".
    /// When non-nil, `persistToLibrary` wraps the extracted metric value in `WorkbenchMetricOverrideInfo`
    /// and writes `newValue` as the stored value. Cleared after a successful persist.
    var pendingMetricOverride: WorkbenchMetricOverrideCandidate? = nil {
        didSet { noteOverrideChanged(\.hcOverrideRunToken, isSet: pendingMetricOverride != nil) }
    }

    /// Per-series AHE metrics extracted from the most recently rendered plot, keyed by sampleKey.
    /// Updated on every render (including preview renders without persist).
    /// Single-sample: one entry; multi-sample: one entry per curve.
    private(set) var lastExtractedMetrics: [String: AHEExtractedMetric] = [:]

    /// A pending manual correction for the extracted R_AHE value.
    /// Mirrors `pendingMetricOverride` but for the R_AHE metric. Cleared after a successful persist.
    var pendingRAHEOverride: WorkbenchMetricOverrideCandidate? = nil {
        didSet { noteOverrideChanged(\.raheOverrideRunToken, isSet: pendingRAHEOverride != nil) }
    }

    // MARK: - Sample Result candidates (Task 12)

    /// Identity of the analysis run the current candidates belong to. Bumped when a run starts, fails,
    /// is cancelled or commits, and when the plot is cleared or a Pack is restored, so a stale candidate
    /// or an open assignment panel can never be confirmed.
    @ObservationIgnored private(set) var resultRunToken: UInt64 = 0
    /// Bumped on every override edit; a panel built from an earlier edit is stale.
    @ObservationIgnored private(set) var resultOverrideRevision: UInt64 = 0
    @ObservationIgnored private(set) var hcOverrideRunToken: UInt64?
    @ObservationIgnored private(set) var raheOverrideRunToken: UInt64?
    /// Per-sample verdicts of the last successful run (only valid while `candidateVerdictsRunToken == resultRunToken`).
    private(set) var candidateVerdicts: [String: AHECandidateAvailability] = [:]
    @ObservationIgnored private(set) var candidateVerdictsRunToken: UInt64?
    /// Library write session the verdicts were produced under; a different session (Library switched) makes them unusable.
    @ObservationIgnored private(set) var candidateLibrarySession: String?
    /// Current Library write session; injectable so tests need not touch the process-wide lease.
    @ObservationIgnored var librarySessionProvider: () -> String? = { LibraryWriteLease.shared.sessionID }
    /// Status line after a successful assignment (separate from save/analysis messages).
    var resultAssignmentMessage: String?
    /// Increments whenever candidates may have changed, so views and open panels refresh.
    private(set) var candidateEpoch: Int = 0

    var displayUnitSettings = WorkbenchDisplayUnitSettings()

    /// The magnetic-field display unit for the current chart, selected by magnitude from
    /// `ingestionResult.series.x` (always canonical Tesla — see `IngestAHESelectionsUseCase`).
    /// Transient/derived, not persisted; matches what `BuildAHEPlotPayloadUseCase` renders.
    var fieldDisplayUnit: MagneticFieldUnit {
        guard let ingestion = ingestionResult else { return .tesla }
        return WorkbenchMagneticFieldDisplayPolicy.preferredUnit(canonicalTeslaValues: ingestion.series.flatMap(\.x))
    }

    /// Convenience: Hc from the first (or only) extracted metric, for single-sample UI binding.
    var lastExtractedHc: Double? { lastExtractedMetrics.values.first?.hc }

    /// Convenience: R_AHE from the first (or only) extracted metric, for single-sample UI binding.
    var lastExtractedRAHE: Double? { lastExtractedMetrics.values.first?.rAHE }

    // MARK: - Warning log

    var warningLog: WorkbenchWarningLog = WorkbenchWarningLog()

    // MARK: - Standard (V2) inputs and formal Plot (WP3–WP4)

    /// What the last successful run read from the Library (V2 only; nil for V1 or mixed input).
    /// Formal Plot saving and Sample Result assignment bind to these identities and revisions.
    private(set) var analysisCapture: XYCurvesAnalysisCapture?
    /// The Plot the user explicitly opened from the Library; dropped when the data it was made from changes.
    var openedFormalPlotTarget: FormalPlotReplaceTarget?
    var isSavingFormalPlot: Bool = false
    @ObservationIgnored var pendingFormalPlotSave: (fingerprint: String, operationID: String)?
    /// True while a display-only redraw is in flight; a Plot is never saved from a figure older than the controls.
    private(set) var isDisplayRendering: Bool = false
    /// Test seam: how a V2 selection is read. Default: `LibraryAssetService.resolveMeasurementInput`.
    @ObservationIgnored var standardInputResolverFactory: ((String) -> IngestAHESelectionsUseCase.StandardInputResolver)?
    @ObservationIgnored var backgroundCorrector: AHEPlotComputation.BackgroundCorrector = { AHEBackgroundCorrectionUseCase().correctedSeries($0) }
    @ObservationIgnored var metricExtractor: AHEPlotComputation.MetricExtractor?
    @ObservationIgnored var renderPipeline: @Sendable (WorkbenchRenderPipeline.Input) throws -> WorkbenchRenderPipeline.Output = { try WorkbenchRenderPipeline.render($0) }
    /// Why selected V2 hits were not turned into curves (shown with the run's warnings).
    @ObservationIgnored private var preflightWarnings: [String] = []

    // MARK: - Ingestion cache (for style-only re-render)

    private(set) var ingestionResult: AHEIngestionResult?
    @ObservationIgnored private(set) var cachedCorrectedSeries: [WorkbenchPlotSeries]?

    // MARK: - Related charts (hover popover)

    private(set) var relatedChartsGrouped: [String: [WorkbenchResultReference]] = [:]
    @ObservationIgnored private(set) var relatedChartsTask: Task<Void, Never>?

    func refreshRelatedCharts() {
        relatedChartsTask?.cancel()
        relatedChartsTask = nil

        let keys = lastRenderedSampleKeys
        let rootPath = lastLibraryRootPath
        // TODO(boundary): replace raw root-path probing with a shared library-root access helper.
        guard !keys.isEmpty, !rootPath.isEmpty else {
            relatedChartsGrouped = [:]
            return
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        guard env.fileManager.fileExists(atPath: rootPath) else {
            relatedChartsGrouped = [:]
            return
        }
        relatedChartsTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                LoadRelatedChartsUseCase().execute(sampleKeys: keys, libraryRootURL: rootURL)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.relatedChartsGrouped = result
        }
    }

    // MARK: - Multi-tab render state (shell capability)

    var tabs = TabRenderManager<AHEWorkbenchTab>(defaultTab: .ahe, showPlotGrid: false)
    var globalPlotDefaults: [String: String] = [:]

    // MARK: - Title template

    var titleTemplate: String = "#tab #device #sample"
    /// Tokens of the rendered sample, as the title resolver sees them.
    var titleDataTokens: [String: String] {
        AHEPlotComputation.titleTokens(
            sampleKeys: lastRenderedSampleKeys,
            sampleLabelsByKey: lastRenderedSampleLabelsByKey,
            numericDisplayByKey: cachedSampleNumericDisplay,
            conditionsByKey: lastRenderedConditionsBySampleKey
        )
    }

    var minGapFraction: Double = 0
    /// Cached per-sample numericDisplay from library index, populated by WorkbenchFeatureStore.
    var cachedSampleNumericDisplay: [String: [String: String]] = [:]

    // MARK: - Context set by WorkbenchFeatureStore after search

    /// Updated by WorkbenchFeatureStore when search results change.
    var cachedSearchResults: [WorkflowMeasurementSearchHit] = []
    /// Updated by WorkbenchFeatureStore when a search runs. Required for artifact I/O.
    var lastLibraryRootPath: String = ""

    /// Sample keys snapshot from the render that produced current plot.
    @ObservationIgnored
    private(set) var lastRenderedSampleKeys: [String] = []
    /// Per-sample conditions snapshot from the render.
    @ObservationIgnored
    private(set) var lastRenderedConditionsBySampleKey: [String: [String: String]] = [:]
    /// Per-sample display labels snapshot from the render (avoids reading stale search cache on rerender).
    @ObservationIgnored
    private(set) var lastRenderedSampleLabelsByKey: [String: String] = [:]

    // MARK: - Analysis Pack (vault integration)

    @ObservationIgnored var vault: AnalysisVault?
    var activePackID: AnalysisPack.ID?

    // MARK: - Cached input files (for pack fingerprint)

    @ObservationIgnored private(set) var cachedInputFiles: [String] = []

    // MARK: - Environment

    let workflowID: String
    @ObservationIgnored private let env: WorkbenchEnvironment

    init(workflowID: String, env: WorkbenchEnvironment = .live) {
        self.workflowID = workflowID
        self.env = env
    }

    // MARK: - Private

    @ObservationIgnored
    var plotTask: Task<Void, Never>?

    @ObservationIgnored private var _renderRevision: UInt64 = 0
    deinit {
        plotTask?.cancel()
        relatedChartsTask?.cancel()
    }

    // MARK: - Rerender (style-only, from cached ingestion)

    private func _rerenderActiveTab() {
        PerfCounters.renderCalls += 1
        print("[PERF][count] render workspace=AHE tab=\(tabs.activeTab) count=\(PerfCounters.renderCalls)")
        guard let ingestion = ingestionResult else { return }
        let corrected = cachedCorrectedSeries ?? backgroundCorrector(ingestion.series)
        if cachedCorrectedSeries == nil { cachedCorrectedSeries = corrected }
        let tabState = tabs.activeState
        let capturedGlobalPlotDefaults = globalPlotDefaults
        let capturedShowPlotGrid = tabs.showPlotGrid
        let capturedSeriesRenderMode = tabs.seriesRenderMode
        let capturedChartStyleOverrides = tabs.chartStyleOverrides
        let capturedLegendAnchor = tabs.legendAnchor
        let capturedRenderPipeline = renderPipeline
        let resolvedTitle = AHEPlotComputation.title(
            template: titleTemplate, titleOverride: tabState.titleOverride, tokens: titleDataTokens
        )
        let payloads = AHEPlotComputation.payloads(
            ingestion: ingestion, title: resolvedTitle, seriesOrder: tabState.seriesOrder,
            hiddenSeriesKeys: tabState.hiddenSeriesKeys, minGapFraction: minGapFraction,
            displayUnits: displayUnitSettings.units, correctedSeries: corrected
        )
        let input = tabs.buildPipelineInput(
            payload: payloads.displayPayload,
            globalPlotDefaults: capturedGlobalPlotDefaults,
            tabState: WorkbenchTabDisplayStateSnapshot(
                titleOverride: tabState.titleOverride, xLabelOverride: tabState.xLabelOverride,
                yLabelOverride: tabState.yLabelOverride, seriesLabelOverrides: tabState.seriesLabelOverrides,
                legendPoint: tabState.legendPoint?.cgPoint, hiddenSeriesKeys: tabState.hiddenSeriesKeys,
                hiddenPointLabelsBySeries: tabState.hiddenPointLabelIndicesBySeries, seriesOrder: tabState.seriesOrder,
                axisRangeOverride: tabState.axisRangeOverride, tickOverride: tabState.tickOverride,
                showPointTags: tabState.showPointTags
            ),
            showPlotGrid: capturedShowPlotGrid, seriesRenderMode: capturedSeriesRenderMode,
            chartStyleOverrides: capturedChartStyleOverrides, legendAnchor: capturedLegendAnchor, for: .ahe
        )

        plotTask?.cancel()
        _renderRevision &+= 1
        let revision = _renderRevision
        isDisplayRendering = true
        plotTask = Task { [weak self] in
            guard let self else { return }
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try capturedRenderPipeline(input)
                }.value
                guard !Task.isCancelled, self._renderRevision == revision else { return }
                self.tabs.applyPipelineOutput(
                    output,
                    displayPayload: payloads.displayPayload,
                    manifestPayload: payloads.manifestPayload,
                    for: .ahe
                )
                self.isDisplayRendering = false
            } catch is CancellationError {
                // cancelled — no-op
            } catch {
                guard self._renderRevision == revision else { return }
                self.isDisplayRendering = false
                self.plotMessage = "Re-render failed: \(error.localizedDescription)"
            }
        }
    }

    private func noteOverrideChanged(_ tokenPath: ReferenceWritableKeyPath<AHEWorkspaceStore, UInt64?>, isSet: Bool) {
        resultOverrideRevision &+= 1
        self[keyPath: tokenPath] = isSet ? resultRunToken : nil
        candidateEpoch &+= 1
    }

    /// Makes every earlier candidate and open assignment panel stale.
    private func invalidateResultCandidates() {
        resultRunToken &+= 1
        candidateVerdicts = [:]
        candidateVerdictsRunToken = nil
        candidateLibrarySession = nil
        candidateEpoch &+= 1
    }

    func clearPlot() {
        invalidateResultCandidates()
        resultAssignmentMessage = nil
        plotTask?.cancel()
        plotTask = nil
        tabs.clearAll()
        currentRunTrace = nil
        warningLog.clear()
        ingestionResult = nil
        cachedCorrectedSeries = nil
        analysisCapture = nil
        openedFormalPlotTarget = nil
        isDisplayRendering = false
        persistenceOutcome = nil
        pendingMetricOverride = nil
        pendingRAHEOverride = nil
        lastExtractedMetrics = [:]
        isPlotRendering = false
        plotMessage = nil
        saveMessage = nil
        cachedInputFiles = []
        activePackID = nil
        relatedChartsTask?.cancel()
        relatedChartsTask = nil
        relatedChartsGrouped = [:]
    }

    func clearResults() {
        cachedSearchResults = []
        cachedSampleNumericDisplay = [:]
    }

    func updateHcCandidate(rawValue: String, rawReason: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { pendingMetricOverride = nil; return }
        guard let parsed = Double(trimmed) else { pendingMetricOverride = nil; return }
        let reason = rawReason.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = WorkbenchMetricOverrideCandidate(
            proposedValue: parsed,
            reason: reason.isEmpty ? "visual check" : reason,
            source: .manual
        )
        // An unchanged value is not a new confirmation for the current analysis.
        if next != pendingMetricOverride { pendingMetricOverride = next }
    }

    func updateRAHECandidate(rawValue: String, rawReason: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { pendingRAHEOverride = nil; return }
        guard let parsed = Double(trimmed) else { pendingRAHEOverride = nil; return }
        let reason = rawReason.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = WorkbenchMetricOverrideCandidate(
            proposedValue: parsed,
            reason: reason.isEmpty ? "visual check" : reason,
            source: .manual
        )
        if next != pendingRAHEOverride { pendingRAHEOverride = next }
    }

    // MARK: - Override applicability

    /// An override can only be confirmed against the computed value of exactly one analysed Sample.
    var canConfirmOverride: Bool {
        lastRenderedSampleKeys.count == 1 && lastExtractedMetrics[lastRenderedSampleKeys[0]] != nil
    }

    /// The pending override, only while it is confirmed for the current analysis run. A value
    /// entered for an earlier run (or before a Pack restore) is retained but not effective.
    func applicableOverride(_ metric: AHEResultMetric) -> WorkbenchMetricOverrideCandidate? {
        let override = metric == .hc ? pendingMetricOverride : pendingRAHEOverride
        let token = metric == .hc ? hcOverrideRunToken : raheOverrideRunToken
        return canConfirmOverride && token == resultRunToken ? override : nil
    }

    /// Explicit user confirmation that a retained value applies to the current analysis.
    func reconfirmOverride(_ metric: AHEResultMetric) {
        guard canConfirmOverride else { return }
        switch metric {
        case .hc: if let override = pendingMetricOverride { pendingMetricOverride = override }
        case .rAHE: if let override = pendingRAHEOverride { pendingRAHEOverride = override }
        }
    }

    // MARK: - Save to Library

    func persistToLibrary(onComplete: (() -> Void)? = nil) {
        guard let png = activeChartPNG else { saveMessage = "No chart to save. Render first."; return }
        guard let payload = activeChartManifestPayload else { saveMessage = "No manifest payload available."; return }
        executeSave(
            input: SaveActiveChartInput(
                png: png, payload: payload, sampleKeys: activeChartSampleKeys,
                libraryRootPath: lastLibraryRootPath, metrics: buildActiveChartMetrics()
            ),
            onComplete: onComplete
        )
    }

    func applyPersistenceOutcome(_ outcome: PersistenceOutcome) {
        persistenceOutcome = outcome
    }

    func didCompleteSave(outcome: PersistenceOutcome) {
        switch outcome {
        case .success:
            // Only an override that was part of the save is consumed; a retained one stays.
            if applicableOverride(.hc) != nil { pendingMetricOverride = nil }
            if applicableOverride(.rAHE) != nil { pendingRAHEOverride = nil }
            self.persistCount += 1
        case .partial:
            self.persistCount += 1
        case .failure:
            break
        }
    }

    // MARK: - Private helpers

    private func buildAHESelections(fromSelectedHits hits: [WorkflowMeasurementSearchHit]) -> [AHEPlotSelectionItem] {
        var selections: [AHEPlotSelectionItem] = []
        preflightWarnings = []
        for hit in hits {
            let channels: [AHEChannel]
            if hit.inputRef != nil {
                // A standard input never defaults to ch1: only the channels confirmed for the owning Sample count.
                let mapped = hit.channels.compactMap { AHEChannel(rawValue: $0.lowercased()) }
                guard !mapped.isEmpty else {
                    preflightWarnings.append(
                        "Skipped [\(hit.sampleKey)]: no channel is confirmed for this Sample in this file. Add the channels from the Library first."
                    )
                    continue
                }
                channels = mapped
            } else if hit.channels.isEmpty {
                channels = [.ch1]
            } else {
                let mapped = hit.channels.compactMap { AHEChannel(rawValue: $0.lowercased()) }
                channels = mapped.isEmpty ? [.ch1] : mapped
            }
            for ch in channels {
                selections.append(AHEPlotSelectionItem(
                    sampleKey: hit.sampleKey,
                    sourceFilePath: hit.measurementFilePath,
                    channel: ch,
                    conditions: hit.conditions,
                    workflowID: hit.workflowID,
                    sampleSubstrate: hit.sampleSubstrate,
                    batchID: hit.batchID,
                    hitID: hit.id,
                    inputRef: hit.inputRef
                ))
            }
        }
        return selections
    }

    /// Default read of a standard Dataset for AHE: through the Library's single input seam, then only a
    /// confirmed AHE measurement qualifies. Ownership, revision, and semantic columns are verified by the consumer.
    nonisolated static func defaultStandardInputResolver(rootPath: String) -> IngestAHESelectionsUseCase.StandardInputResolver {
        return { ref in
            guard case let .datasetV2(datasetID, _, sampleUID, _, _) = ref else { throw LibraryAssetError.v2Required }
            guard !rootPath.isEmpty else { throw LibraryAssetError.v2Required }
            let service = LibraryAssetService(libraryStore: LibraryStore())
            let resolved = try service.resolveMeasurementInput(
                datasetID: datasetID, expectedSampleUID: sampleUID, rootURL: URL(fileURLWithPath: rootPath, isDirectory: true)
            )
            if resolved.isSampleTrashed {
                throw LibraryAssetError.ownershipViolation("the owning sample of '\(datasetID)' is in the Trash")
            }
            guard resolved.workflowID?.lowercased() == "ahe" else {
                throw LibraryAssetError.invalidPayload("this file is not confirmed as an AHE measurement")
            }
            return resolved
        }
    }
}

// MARK: - WorkbenchCartesianXYPlottingStore conformance

extension AHEWorkspaceStore: WorkbenchCartesianXYPlottingStore {
}

// MARK: - ActiveChartProviding conformance

extension AHEWorkspaceStore: ActiveChartProviding {

    var activeChartPNG: Data? { tabs.activeImageData }

    var activeChartManifestPayload: WorkbenchPlotPayload? { tabs.activeManifestPayload }

    var activeChartSampleKeys: [String] { lastRenderedSampleKeys }

    func buildActiveChartMetrics() -> [PendingMetricEntry] {
        let sampleKeys = lastRenderedSampleKeys
        let isSingleSample = sampleKeys.count == 1
        let generatedAt = Date()
        let conditionsBySampleKey = lastRenderedConditionsBySampleKey

        var entries: [PendingMetricEntry] = []
        for key in sampleKeys {
            guard let metric = lastExtractedMetrics[key] else { continue }
            let conditions = conditionsBySampleKey[key] ?? [:]

            // Hc
            let hcValue: Double
            let hcOverride: WorkbenchMetricOverrideInfo?
            if isSingleSample, let override = applicableOverride(.hc) {
                hcValue = override.proposedValue
                hcOverride = WorkbenchMetricOverrideInfo(
                    oldValue: metric.hc, newValue: override.proposedValue,
                    reason: override.reason, source: override.source, at: generatedAt
                )
            } else {
                hcValue = metric.hc
                hcOverride = nil
            }
            entries.append(PendingMetricEntry(
                sampleKey: key, metric: AHEDataFieldKey.hc.rawValue, value: hcValue,
                canonicalUnit: "T", conditions: conditions, overrideInfo: hcOverride
            ))

            // R_AHE
            let rAHEValue: Double
            let rAHEOverride: WorkbenchMetricOverrideInfo?
            if isSingleSample, let override = applicableOverride(.rAHE) {
                rAHEValue = override.proposedValue
                rAHEOverride = WorkbenchMetricOverrideInfo(
                    oldValue: metric.rAHE, newValue: override.proposedValue,
                    reason: override.reason, source: override.source, at: generatedAt
                )
            } else {
                rAHEValue = metric.rAHE
                rAHEOverride = nil
            }
            entries.append(PendingMetricEntry(
                sampleKey: key, metric: AHEDataFieldKey.rAHE.rawValue, value: rAHEValue,
                canonicalUnit: "Ω", conditions: conditions, overrideInfo: rAHEOverride
            ))
        }
        return entries
    }
}

// MARK: - AnalysisPackProviding conformance

extension AHEWorkspaceStore: AnalysisPackProviding, PackRestoreFailureReporting {
    typealias PackConfig = AHEPackConfig
    typealias PackResult = AHEPackResult

    var packWorkflowID: String { workflowID }
    /// A run on standard (V2) data is not stored as an Analysis Pack (a Pack would hold paths/series, not Library identity).
    var packSupported: Bool { analysisCapture == nil }
    var packInputFiles: [String] { cachedInputFiles }
    var packSampleKeys: [String] { lastRenderedSampleKeys }
    var hasAnalysisResult: Bool { tabs.activeImageData != nil }

    var analysisMessage: String? {
        get { plotMessage }
        set { plotMessage = newValue }
    }

    func buildPackConfig() -> AHEPackConfig {
        let splitOverrides = WorkbenchChartStyle.splitGlobalPlotDefaults(from: tabs.chartStyleOverrides)
        let result = AnalysisPackSearchContext(cachedSearchResults: cachedSearchResults, selectionReading: selectionReading, workflowID: workflowID)
        return AHEPackConfig(
            titleTemplate: titleTemplate, showPlotGrid: tabs.showPlotGrid, minGapFraction: minGapFraction,
            legendAnchor: tabs.legendAnchor, seriesRenderMode: tabs.seriesRenderMode,
            chartStyleOverrides: splitOverrides.local, tabStates: tabs.snapshotStates(keyFor: { $0.rawValue }),
            cachedSearchResults: result.cachedSearchResults, selectedSearchResultIDs: result.selectedSearchResultIDs,
            searchQueryText: ""
        )
    }

    func buildPackResult() -> AHEPackResult {
        AHEPackResult(ingestionResult: ingestionResult)
    }

    func autoPackLabel() -> String {
        analysisPackLabel(
            sampleBatchAndSubstrate: titleDataTokens["sample"],
            device: nil,
            fallback: "AHE"
        )
    }

    func cancelInflightWork() {
        invalidateResultCandidates()
        plotTask?.cancel()
        plotTask = nil
    }

    func restoreFromPack(config: AHEPackConfig, result: AHEPackResult, pack: AnalysisPack,
                         restoreSearchState: @escaping ([WorkflowMeasurementSearchHit], String) -> Void,
                         seedSelection: @escaping (Set<String>, [WorkflowMeasurementSearchHit]) -> Void) {
        packRestoreErrorMessage = nil
        // A restored plot is never a source of Sample Result candidates (design §3): the cached branch
        // does not recompute, and the legacy branch recomputes through `runAnalysis`.
        invalidateResultCandidates()
        // Restore plot controls
        titleTemplate = config.titleTemplate
        tabs.showPlotGrid = config.showPlotGrid
        minGapFraction = config.minGapFraction
        tabs.legendAnchor = config.legendAnchor
        tabs.seriesRenderMode = config.seriesRenderMode
        let splitOverrides = WorkbenchChartStyle.splitGlobalPlotDefaults(from: config.chartStyleOverrides)
        if !splitOverrides.global.isEmpty { globalPlotDefaults = splitOverrides.global }
        tabs.chartStyleOverrides = splitOverrides.local

        // Restore per-tab states
        tabs.restoreStates(config.tabStates) { AHEWorkbenchTab(rawValue: $0) }

        // Restore search selection
        cachedSearchResults = config.cachedSearchResults
        seedSelection(Set(config.selectedSearchResultIDs), config.cachedSearchResults)

        // Restore results
        ingestionResult = result.ingestionResult
        cachedCorrectedSeries = nil

        // Restore cached persistence state
        cachedInputFiles = pack.filePaths
        lastRenderedSampleKeys = pack.sampleKeys
        // A Pack stores no computed metrics; those of an earlier run belong to other data.
        lastExtractedMetrics = [:]
        let selectedIDs = Set(config.selectedSearchResultIDs)
        let orderedRestoredHits = config.cachedSearchResults.filter { selectedIDs.contains($0.id) }
            + config.cachedSearchResults.filter { !selectedIDs.contains($0.id) }
        var restoredLabels: [String: String] = [:]
        var restoredConditions: [String: [String: String]] = [:]
        for key in pack.sampleKeys {
            if let hit = orderedRestoredHits.first(where: { $0.sampleKey == key }) {
                restoredLabels[key] = hit.sampleBatchAndSubstrate
                restoredConditions[key] = hit.conditions
            }
        }
        lastRenderedSampleLabelsByKey = restoredLabels
        lastRenderedConditionsBySampleKey = restoredConditions

        // Restore library root from vault
        if lastLibraryRootPath.isEmpty, let root = vault?.libraryRootPath {
            lastLibraryRootPath = root
        }

        restoreSearchState(config.cachedSearchResults, config.searchQueryText)

        // Re-render (and refresh related charts) from cached ingestion, or re-analyse a legacy pack
        if ingestionResult != nil {
            _rerenderActiveTab()
            refreshRelatedCharts()
        } else {
            // Legacy pack with no cached ingestion result: build a snapshot from the
            // just-restored (and already reconciled) selection/search state and run once,
            // synchronously, at restore time — not a live re-read during an in-flight run.
            let ids = selectionReading?.selectedIDs(for: workflowID) ?? []
            let hits = cachedSearchResults.filter { ids.contains($0.id) }
            runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
                workflowID: workflowID,
                queryText: config.searchQueryText,
                selectedIDs: ids,
                selectedHits: hits,
                sourceHitCount: cachedSearchResults.count,
                selectionSource: .canonicalSnapshot
            ))
        }
    }
}

// MARK: - WorkbenchWorkspaceProviding conformance

extension AHEWorkspaceStore: WorkbenchWorkspaceProviding {

    var isAnalyzing: Bool { isPlotRendering }

    func runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot) {
        let sourceHits = selectedHitsSnapshot.selectedHits
        let selections = buildAHESelections(fromSelectedHits: selectedHitsSnapshot.selectedHits)
        _runAnalysisWithPreparedSelections(selections, sourceHits: sourceHits)
    }

    private func _runAnalysisWithPreparedSelections(
        _ selections: [AHEPlotSelectionItem],
        sourceHits: [WorkflowMeasurementSearchHit]
    ) {
        guard !selections.isEmpty else {
            plotMessage = preflightWarnings.first ?? "Select at least one AHE measurement to plot."
            return
        }
        let capturedTemplate = titleTemplate
        let capturedMinGapFraction = minGapFraction
        let capturedSampleInfoByKey: [String: (sampleLabel: String, numericDisplay: [String: String])] = {
            var map: [String: (sampleLabel: String, numericDisplay: [String: String])] = [:]
            for sel in selections where map[sel.sampleKey] == nil {
                let searchHit = sourceHits.first(where: { $0.sampleKey == sel.sampleKey })
                map[sel.sampleKey] = (
                    sampleLabel: searchHit?.sampleBatchAndSubstrate ?? "",
                    numericDisplay: cachedSampleNumericDisplay[sel.sampleKey] ?? [:]
                )
            }
            return map
        }()
        let capturedTabState = tabs.activeState

        let capturedNumericDisplay = cachedSampleNumericDisplay
        let runPreflightWarnings = preflightWarnings
        let hasStandardInput = selections.contains { $0.inputRef != nil }
        let resolver: AHEPlotComputation.StandardInputResolver? = hasStandardInput
            ? (standardInputResolverFactory ?? { AHEWorkspaceStore.defaultStandardInputResolver(rootPath: $0) })(lastLibraryRootPath)
            : nil
        let capturedLibraryRoot = lastLibraryRootPath

        invalidateResultCandidates()
        let runLibrarySession = librarySessionProvider()
        resultAssignmentMessage = nil
        plotTask?.cancel()
        _renderRevision &+= 1
        let revision = _renderRevision
        isPlotRendering = true
        plotMessage = nil
        saveMessage = nil
        // Clear the stale rendered output (not the full tabs.clearOutputs(), which also wipes
        // the source-identity tracking key) so preparedState can still detect a source change
        // and clear axisRangeOverride via the centralized path below.
        tabs.clearOutputPreservingSourceIdentity(for: .ahe)
        currentRunTrace = nil
        persistenceOutcome = nil

        let seriesCount = selections.count
        let capturedDisplayUnits = displayUnitSettings.units
        let capturedBackgroundCorrector = backgroundCorrector
        let capturedMetricExtractor = metricExtractor
        let capturedRenderPipeline = renderPipeline
        plotTask = Task { [weak self] in
            guard let self else { return }
            let analysis: AHEPlotComputation.Analysis
            let payload: AHEPlotPayloads
            do {
                (analysis, payload) = try await Task.detached(priority: .userInitiated) {
                    let analysis = try AHEPlotComputation.analyze(
                        selections: selections, numericDisplayBySample: capturedNumericDisplay,
                        sampleLabelsBySampleKey: capturedSampleInfoByKey.mapValues(\.sampleLabel),
                        resolveStandardInput: resolver, correctBackground: capturedBackgroundCorrector,
                        extractMetrics: capturedMetricExtractor
                    )
                    let resolvedTitle = AHEPlotComputation.title(
                        template: capturedTemplate, titleOverride: capturedTabState.titleOverride,
                        tokens: AHEPlotComputation.titleTokens(
                            sampleKeys: analysis.sampleKeys, sampleLabelsByKey: analysis.sampleLabelsBySampleKey,
                            numericDisplayByKey: capturedSampleInfoByKey.mapValues(\.numericDisplay),
                            conditionsByKey: analysis.conditionsBySampleKey
                        )
                    )
                    let payloads = AHEPlotComputation.payloads(
                        ingestion: analysis.ingestion, title: resolvedTitle, seriesOrder: capturedTabState.seriesOrder,
                        hiddenSeriesKeys: capturedTabState.hiddenSeriesKeys, minGapFraction: capturedMinGapFraction,
                        displayUnits: capturedDisplayUnits, correctedSeries: analysis.correctedSeries
                    )
                    return (analysis, payloads)
                }.value
            } catch is CancellationError {
                guard self._renderRevision == revision else { return }
                self.invalidateResultCandidates()
                self.isDisplayRendering = false; self.isPlotRendering = false
                return
            } catch {
                guard self._renderRevision == revision else { return }
                self.invalidateResultCandidates()
                self.tabs.clearOutputs()
                self.analysisCapture = nil
                self.isDisplayRendering = false; self.isPlotRendering = false
                self.plotMessage = "Plot failed: \(error.localizedDescription)"
                return
            }
            guard !Task.isCancelled, self._renderRevision == revision else { return }
            // Commit analysis outputs before rendering so a render failure preserves succeeded metrics.
            let ingestion = analysis.ingestion
            self.ingestionResult = ingestion
            self.cachedCorrectedSeries = analysis.correctedSeries
            for w in runPreflightWarnings + ingestion.warnings { self.appendWarning(source: "Ingestion", message: w) }
            if let metricFailure = analysis.metricFailureReason { self.appendWarning(source: "Metrics", message: metricFailure) }
            self.analysisCapture = Self.makeCapture(
                selections: selections, ingestion: ingestion, resolvedInputs: analysis.resolvedInputs, libraryRootPath: capturedLibraryRoot
            )
            if let opened = self.openedFormalPlotTarget,
               Set(self.analysisCapture?.inputs.map { PlotInputKey(datasetID: $0.datasetID, channelID: $0.channelID) } ?? []) != Set(opened.expectedInputs) {
                self.openedFormalPlotTarget = nil
            }
            self.lastExtractedMetrics = analysis.metrics
            self.invalidateResultCandidates()
            self.candidateVerdicts = analysis.candidateVerdicts
            self.candidateVerdictsRunToken = self.resultRunToken
            self.candidateLibrarySession = runLibrarySession
            self.lastRenderedSampleKeys = analysis.sampleKeys
            self.lastRenderedConditionsBySampleKey = analysis.conditionsBySampleKey
            self.lastRenderedSampleLabelsByKey = analysis.sampleLabelsBySampleKey
            self.cachedInputFiles = selections.map(\.inputKey)
            let input = self.tabs.buildPipelineInput(
                payload: payload.displayPayload, globalPlotDefaults: self.globalPlotDefaults,
                policy: .clearDisplayOverridesIfSourceChanged, for: .ahe
            )
            do {
                let pipelineOutput = try await Task.detached(priority: .userInitiated) {
                    try capturedRenderPipeline(input)
                }.value
                guard !Task.isCancelled, self._renderRevision == revision else { return }
                self.tabs.applyPipelineOutput(
                    pipelineOutput, displayPayload: payload.displayPayload,
                    manifestPayload: payload.manifestPayload, for: .ahe,
                    policy: .clearDisplayOverridesIfSourceChanged
                )
                for w in pipelineOutput.warnings { self.appendWarning(source: "Legend", message: w) }
                self.isDisplayRendering = false
                self.commitRunTrace()
                self.isPlotRendering = false
                self.plotMessage = analysis.metricFailureReason.map {
                    "Rendered \(seriesCount) series (metric warning: \($0))"
                } ?? "Rendered \(seriesCount) series."
                self.refreshRelatedCharts()
            } catch is CancellationError {
                guard self._renderRevision == revision else { return }
                self.invalidateResultCandidates()
                self.isDisplayRendering = false; self.isPlotRendering = false
            } catch {
                guard self._renderRevision == revision else { return }
                self.tabs.clearOutputs()
                self.isDisplayRendering = false; self.isPlotRendering = false
                self.appendWarning(source: "Render", message: error.localizedDescription)
                self.plotMessage = "Plot failed: \(error.localizedDescription)"
            }
        }
    }

    func rerenderForStyleChange() { _rerenderActiveTab() }

    func buildRunTrace() -> WorkbenchRunTraceProjection? {
        guard !cachedInputFiles.isEmpty else { return nil }
        // Reuse the axis mapping BuildAHEPlotPayloadUseCase actually produced for the
        // rendered chart, rather than independently reconstructing it here — avoids the two
        // call sites drifting apart. Falls back to the same vocabulary call only if a
        // manifest payload isn't available yet (defensive; shouldn't happen once
        // cachedInputFiles is non-empty).
        let axisMapping = activeChartManifestPayload?.axisMapping ?? WorkbenchAxisMapping(
            xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .externalMagneticField, unit: fieldDisplayUnit),
            yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .raheCombined)
        )
        return WorkbenchRunTraceProjection(
            runID: UUID().uuidString,
            workflowID: workflowID,
            inputFiles: cachedInputFiles,
            axisMapping: axisMapping,
            semanticParams: ["series": "\(lastRenderedSampleKeys.count)"],
            outputImagePath: "",
            manifestPath: "",
            generatedAt: Date()
        )
    }

    var activeImageData: Data? { tabs.activeImageData }
    var activePdfData: Data? { tabs.activePdfData }
    var activeLayout: WorkbenchPlotLayout? { tabs.activeLayout }
    var seriesLabelOverrides: [String: String] { tabs.activeSeriesLabelOverrides }
    var relatedCharts: [WorkbenchResultReference]? {
        guard let payload = tabs.activeManifestPayload else { return nil }
        let inputFiles = payload.series.compactMap(\.sourceRef)
        guard !inputFiles.isEmpty else { return nil }
        let key = InputFilesCanonicalKey.make(from: inputFiles)
        let charts = relatedChartsGrouped[key] ?? []
        return charts.isEmpty ? nil : charts
    }
    var libraryRootURL: URL? {
        lastLibraryRootPath.isEmpty ? nil : URL(fileURLWithPath: lastLibraryRootPath)
    }
}
