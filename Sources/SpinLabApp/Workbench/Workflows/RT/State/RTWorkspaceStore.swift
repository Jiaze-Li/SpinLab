import CryptoKit
import Foundation
import Observation
import SpinLabDomain

/// Isolated state and actions for the RT workflow workspace.
///
/// Owned by `WorkbenchFeatureStore`. Views bind directly to this store.
@MainActor
@Observable
final class RTWorkspaceStore: WorkbenchSaveCoordinating {

    // MARK: - Search / Selection bridge

    var cachedSearchResults: [WorkflowMeasurementSearchHit] = []
    /// Injected by WorkbenchFeatureStore; typed protocol reference to WorkbenchSelectionRuntime.
    @ObservationIgnored weak var selectionReading: (any SelectionReading)?

    // MARK: - Analysis output

    /// Parsed RT results from the last analysis run. One entry per selected hit.
    var rtResults: [RTAnalysisResult] = []
    private(set) var isAnalyzing: Bool = false
    var analysisMessage: String?
    @ObservationIgnored var packRestoreErrorMessage: String? = nil

    /// Save-to-library status message. Written only by `persistToLibrary()`.
    var saveMessage: String?

    // MARK: - Tab render state

    var tabs = TabRenderManager<RTWorkbenchTab>(defaultTab: .rtCurve)
    var globalPlotDefaults: [String: String] = [:]

    // MARK: - Plot controls

    var titleTemplate: String = "#tab #device #sample"
    var minGapFraction: Double = 0

    var showPlotGrid: Bool {
        get { tabs.showPlotGrid }
        set { tabs.showPlotGrid = newValue }
    }

    var seriesRenderMode: SeriesRenderMode {
        get { tabs.seriesRenderMode }
        set { tabs.seriesRenderMode = newValue }
    }

    var chartStyleOverrides: [String: String] {
        get { tabs.chartStyleOverrides }
        set { tabs.chartStyleOverrides = newValue }
    }

    // MARK: - Cached data

    var cachedSampleNumericDisplay: [String: [String: String]] = [:]
    @ObservationIgnored private(set) var cachedInputFiles: [String] = []
    @ObservationIgnored private(set) var cachedSampleKeys: [String] = []
    @ObservationIgnored private var _titleTokens: [String: String] = [:]
    var titleDataTokens: [String: String] { _titleTokens }

    // MARK: - Standard (V2) inputs and formal Plot

    /// What the last successful run read from the Library (nil for V1 or mixed input).
    private(set) var analysisCapture: XYCurvesAnalysisCapture?
    /// The Plot the user explicitly opened from the Library; dropped when the data it was made from changes.
    var openedFormalPlotTarget: FormalPlotReplaceTarget?
    var isSavingFormalPlot: Bool = false
    @ObservationIgnored var pendingFormalPlotSave: (fingerprint: String, operationID: String)?
    /// True while a redraw is in flight; a Plot is never saved from a figure older than the controls.
    private(set) var isDisplayRendering: Bool = false
    /// True after a redraw failed: the figure on screen is older than the controls until one succeeds.
    private(set) var didDisplayRenderFail: Bool = false
    /// Test seam: how a display-only redraw is rendered.
    @ObservationIgnored var displayRender: @Sendable (WorkbenchRenderPipeline.Input) throws -> WorkbenchRenderPipeline.Output = {
        try WorkbenchRenderPipeline.render($0)
    }
    /// Test seam: how a standard selection is read. Default: the Library's single input seam.
    @ObservationIgnored var standardResolverFactory: ((String) -> AnalyzeRTWorkflowUseCase.StandardResolver)?
    var formalPlotSampleNames: [String] { cachedSampleKeys }

    // MARK: - Context from WorkbenchFeatureStore

    var lastLibraryRootPath: String = ""

    // MARK: - Persistence

    private(set) var persistenceOutcome: PersistenceOutcome?
    var currentRunTrace: WorkbenchRunTraceProjection?

    // MARK: - Warning log

    var warningLog: WorkbenchWarningLog = WorkbenchWarningLog()

    // MARK: - Related charts

    private(set) var relatedChartsGrouped: [String: [WorkbenchResultReference]] = [:]
    @ObservationIgnored private var relatedChartsTask: Task<Void, Never>?

    // MARK: - Analysis Pack

    @ObservationIgnored var vault: AnalysisVault?
    var activePackID: AnalysisPack.ID?

    // MARK: - Environment

    let workflowID: String
    @ObservationIgnored private let env: WorkbenchEnvironment

    init(workflowID: String, env: WorkbenchEnvironment = .live) {
        self.workflowID = workflowID
        self.env = env
    }

    // MARK: - Private

    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var _renderRevision: UInt64 = 0

    deinit {
        analysisTask?.cancel()
        relatedChartsTask?.cancel()
    }

    // MARK: - Save to Library

    func applyPersistenceOutcome(_ outcome: PersistenceOutcome) {
        persistenceOutcome = outcome
    }

    func persistToLibrary(onComplete: (() -> Void)? = nil) {
        guard let png = activeChartPNG else {
            saveMessage = "No chart to save. Run analysis first."
            return
        }
        guard let payload = activeChartManifestPayload else {
            saveMessage = "No manifest payload available."
            return
        }
        executeSave(
            input: SaveActiveChartInput(
                png: png,
                payload: payload,
                sampleKeys: activeChartSampleKeys,
                libraryRootPath: lastLibraryRootPath,
                metrics: buildActiveChartMetrics()
            ),
            onComplete: onComplete
        )
    }

    // MARK: - Related charts

    func refreshRelatedCharts() {
        relatedChartsTask?.cancel()
        relatedChartsTask = nil

        let keys = cachedSampleKeys
        let rootPath = lastLibraryRootPath
        guard !keys.isEmpty, !rootPath.isEmpty else {
            relatedChartsGrouped = [:]
            return
        }
        guard env.fileManager.fileExists(atPath: rootPath) else {
            relatedChartsGrouped = [:]
            return
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        relatedChartsTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                LoadRelatedChartsUseCase().execute(sampleKeys: keys, libraryRootURL: rootURL)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.relatedChartsGrouped = result
        }
    }

    // MARK: - Clear

    func clearPlot() {
        analysisTask?.cancel()
        analysisTask = nil
        rtResults = []
        currentRunTrace = nil
        isAnalyzing = false
        analysisMessage = nil
        saveMessage = nil
        _titleTokens = [:]
        warningLog.clear()
        activePackID = nil
        persistenceOutcome = nil
        analysisCapture = nil
        openedFormalPlotTarget = nil
        isDisplayRendering = false
        didDisplayRenderFail = false
        relatedChartsTask?.cancel()
        relatedChartsTask = nil
        relatedChartsGrouped = [:]
        cachedSampleKeys = []
        cachedInputFiles = []
        tabs.clearAll()
    }

    func clearResults() {
        cachedSearchResults = []
        cachedSampleNumericDisplay = [:]
    }

    // MARK: - Re-render (style-only)

    func rerenderForStyleChange() {
        _rerenderActiveTab()
    }

    // MARK: - Private render helpers

    private func _rendererSnapshot() -> RTPlotRenderer {
        var r = RTPlotRenderer()
        r.workflowID = workflowID
        r.titleTemplate = titleTemplate
        r.titleTokens = _titleTokens
        return r
    }

    private func _rerenderActiveTab() {
        PerfCounters.renderCalls += 1
        print("[PERF][count] render workspace=RT tab=\(tabs.activeTab) count=\(PerfCounters.renderCalls)")
        guard !rtResults.isEmpty else { return }
        let tab = tabs.activeTab
        let renderer = _rendererSnapshot()
        guard let payloads = renderer.makePayloads(results: rtResults) else { return }
        let input = tabs.buildPipelineInput(payload: payloads.displayPayload, globalPlotDefaults: globalPlotDefaults, for: tab)
        let displayPayload = payloads.displayPayload
        let manifestPayload = payloads.manifestPayload

        _renderRevision &+= 1
        let revision = _renderRevision
        isDisplayRendering = true
        let render = displayRender

        Task.detached(priority: .userInitiated) { [weak self] in
            let rendered = Result { try render(input) }
            await MainActor.run { [weak self] in
                guard let self, self._renderRevision == revision else { return }
                self.isDisplayRendering = false
                switch rendered {
                case let .success(output):
                    if self.didDisplayRenderFail { self.analysisMessage = nil }
                    self.didDisplayRenderFail = false
                    self.tabs.applyPipelineOutput(output, displayPayload: displayPayload, manifestPayload: manifestPayload, for: tab)
                case let .failure(error):
                    self.didDisplayRenderFail = true
                    // An earlier "Saved…" message is shown in place of this one; it no longer describes the screen.
                    self.saveMessage = nil
                    self.analysisMessage = "The RT figure could not be redrawn: \(error.localizedDescription)"
                }
            }
        }
    }

    func _rerenderAllTabs(policy: DisplayOverridePolicy = .preserveDisplayOverrides) {
        guard !rtResults.isEmpty else { return }
        let renderer = _rendererSnapshot()

        _renderRevision &+= 1
        let revision = _renderRevision

        for tab in RTWorkbenchTab.allCases {
            guard let payloads = renderer.makePayloads(results: rtResults) else { continue }
            let input = tabs.buildPipelineInput(payload: payloads.displayPayload, globalPlotDefaults: globalPlotDefaults, policy: policy, for: tab)
            let displayPayload = payloads.displayPayload
            let manifestPayload = payloads.manifestPayload
            Task.detached(priority: .userInitiated) { [weak self] in
                let output = try? WorkbenchRenderPipeline.render(input)
                await MainActor.run { [weak self] in
                    guard let self, self._renderRevision == revision else { return }
                    guard let output else { return }
                    self.tabs.applyPipelineOutput(output, displayPayload: displayPayload, manifestPayload: manifestPayload, for: tab, policy: policy)
                }
            }
        }
    }

    // MARK: - Pack helpers (private)

    private func _buildPackConfig() -> RTPackConfig {
        let splitOverrides = WorkbenchChartStyle.splitGlobalPlotDefaults(from: tabs.chartStyleOverrides)
        let searchContext = AnalysisPackSearchContext(
            cachedSearchResults: cachedSearchResults,
            selectionReading: selectionReading,
            workflowID: workflowID
        )
        return RTPackConfig(
            titleTemplate: titleTemplate,
            showPlotGrid: tabs.showPlotGrid,
            minGapFraction: minGapFraction,
            legendAnchor: tabs.legendAnchor,
            seriesRenderMode: tabs.seriesRenderMode,
            chartStyleOverrides: splitOverrides.local,
            tabStates: tabs.snapshotStates(keyFor: { $0.stableKey }),
            cachedSearchResults: searchContext.cachedSearchResults,
            selectedSearchResultIDs: searchContext.selectedSearchResultIDs,
            searchQueryText: ""   // filled by caller at WorkbenchFeatureStore level
        )
    }

    private func _buildPackResult() -> RTPackResult {
        RTPackResult(rtResults: rtResults)
    }

    private func _autoPackLabel() -> String {
        analysisPackLabel(
            sampleBatchAndSubstrate: cachedSearchResults.first?.sampleBatchAndSubstrate,
            device: rtResults.first?.device,
            fallback: "Unknown"
        )
    }
}

// MARK: - WorkbenchCartesianXYPlottingStore

extension RTWorkspaceStore: WorkbenchCartesianXYPlottingStore {

    func updateLegendPoint(_ point: CGPoint) {
        tabs.updateLegendPoint(point)
        rerenderForStyleChange()
    }

    func updatePlotTitle(_ title: String) {
        tabs.updateTitleOverride(title)
        rerenderForStyleChange()
    }

    func updateXAxisLabel(_ label: String) {
        tabs.updateXLabelOverride(label)
        rerenderForStyleChange()
    }

    func updateYAxisLabel(_ label: String) {
        tabs.updateYLabelOverride(label)
        rerenderForStyleChange()
    }

    func updateSeriesLabel(identityKey: String, newLabel: String) {
        tabs.updateSeriesLabel(identityKey: identityKey, newLabel: newLabel)
    }

    func updateSeriesVisibility(identityKey: String, isVisible: Bool) {
        tabs.updateSeriesVisibility(identityKey: identityKey, isVisible: isVisible)
    }

    func togglePointLabelVisibility(sampleID: String, pointIndex: Int) {
        tabs.togglePointLabelVisibility(sampleID: sampleID, pointIndex: pointIndex)
        rerenderForStyleChange()
    }

    func updateSeriesOrder(_ order: [String]) {
        tabs.updateSeriesOrder(order.isEmpty ? nil : order)
    }

    func updateAxisBound(_ bound: AxisRangeBound, value: Double?) {
        guard tabs.updateAxisBound(bound, value: value) else { return }
        rerenderForStyleChange()
    }

    /// Atomically clears all four axis-range bounds for the active tab.
    func resetAxisRanges() {
        guard tabs.resetAxisRangeOverride() else { return }
        rerenderForStyleChange()
    }

    func updateTickCount(axis: PlotTickAxis, count: Int) {
        guard tabs.updateTickCount(axis: axis, count: count) else { return }
        rerenderForStyleChange()
    }
}

// MARK: - ActiveChartProviding

extension RTWorkspaceStore: ActiveChartProviding {

    var activeChartPNG: Data? { tabs.activeImageData }

    var activeChartManifestPayload: WorkbenchPlotPayload? { tabs.activeManifestPayload }

    var activeChartSampleKeys: [String] { cachedSampleKeys }

    func buildActiveChartMetrics() -> [PendingMetricEntry] { [] }
}

// MARK: - AnalysisPackProviding

extension RTWorkspaceStore: AnalysisPackProviding, PackRestoreFailureReporting {
    typealias PackConfig = RTPackConfig
    typealias PackResult = RTPackResult

    var packWorkflowID: String { workflowID }
    /// A run on standard (V2) data is not stored as an Analysis Pack (a Pack would hold series, not Library identity).
    var packSupported: Bool { analysisCapture == nil }
    var packInputFiles: [String] { cachedInputFiles }
    var packSampleKeys: [String] { cachedSampleKeys }
    var hasAnalysisResult: Bool { !rtResults.isEmpty }

    func buildPackConfig() -> RTPackConfig { _buildPackConfig() }
    func buildPackResult() -> RTPackResult { _buildPackResult() }
    func autoPackLabel() -> String { _autoPackLabel() }

    func cancelInflightWork() {
        analysisTask?.cancel(); analysisTask = nil
        isAnalyzing = false
    }

    func restoreFromPack(config: RTPackConfig, result: RTPackResult,
                         pack: AnalysisPack,
                         restoreSearchState: @escaping ([WorkflowMeasurementSearchHit], String) -> Void,
                         seedSelection: @escaping (Set<String>, [WorkflowMeasurementSearchHit]) -> Void) {
        packRestoreErrorMessage = nil
        // Restore display settings
        analysisCapture = nil
        openedFormalPlotTarget = nil
        isDisplayRendering = false
        didDisplayRenderFail = false
        tabs.activeTab = .rtCurve
        titleTemplate = config.titleTemplate
        minGapFraction = config.minGapFraction
        tabs.showPlotGrid = config.showPlotGrid
        tabs.legendAnchor = config.legendAnchor
        tabs.seriesRenderMode = config.seriesRenderMode

        let splitOverrides = WorkbenchChartStyle.splitGlobalPlotDefaults(from: config.chartStyleOverrides)
        if !splitOverrides.global.isEmpty {
            globalPlotDefaults = splitOverrides.global
        }
        tabs.chartStyleOverrides = splitOverrides.local

        tabs.restoreStates(config.tabStates) { key in RTWorkbenchTab.allCases.first { $0.stableKey == key } }

        // Restore search and selection state
        cachedSearchResults = config.cachedSearchResults
        seedSelection(Set(config.selectedSearchResultIDs), config.cachedSearchResults)

        // Restore results
        rtResults = result.rtResults

        // Build title tokens from restored search results
        if let hit = config.cachedSearchResults.first {
            var tokens: [String: String] = ["sample": hit.sampleBatchAndSubstrate]
            let numericDisplay = cachedSampleNumericDisplay[hit.sampleKey] ?? [:]
            for (k, v) in numericDisplay { tokens[k] = v }
            if let testTemp = hit.conditions["temperature"], !testTemp.isEmpty { tokens["测试温度"] = testTemp }
            _titleTokens = tokens
        } else {
            _titleTokens = [:]
        }

        cachedInputFiles = pack.filePaths
        cachedSampleKeys = pack.sampleKeys

        if lastLibraryRootPath.isEmpty, let root = vault?.libraryRootPath {
            lastLibraryRootPath = root
        }

        restoreSearchState(config.cachedSearchResults, config.searchQueryText)
        _rerenderAllTabs()
    }
}

// MARK: - WorkbenchWorkspaceProviding

extension RTWorkspaceStore: WorkbenchWorkspaceProviding {

    func runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot) {
        _runAnalysis(selectedHits: _sortedSelectedHits(selectedHitsSnapshot.selectedHits))
    }

    func buildRunTrace() -> WorkbenchRunTraceProjection? {
        guard !cachedInputFiles.isEmpty else { return nil }
        return WorkbenchRunTraceProjection(
            runID: UUID().uuidString,
            workflowID: workflowID,
            inputFiles: cachedInputFiles,
            axisMapping: WorkbenchAxisMapping(
                xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .temperature),
                yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .rxx)
            ),
            semanticParams: ["curves": "\(rtResults.filter { !$0.temperatureK.isEmpty }.count)"],
            outputImagePath: "",
            manifestPath: "",
            generatedAt: Date()
        )
    }

    var activeImageData: Data? { tabs.activeImageData }
    var activePdfData: Data? { tabs.activePdfData }
    var activeLayout: WorkbenchPlotLayout? { tabs.activeLayout }
    var activeSeriesOrder: [String]? { tabs.activeState.seriesOrder }
    var seriesLabelOverrides: [String: String] { tabs.activeSeriesLabelOverrides }
    var canReorderSeries: Bool { tabs.activeOutput.manifestPayload?.seriesReorderable ?? false }

    var relatedCharts: [WorkbenchResultReference]? {
        guard let payload = tabs.activeOutput.manifestPayload else { return nil }
        let inputFiles = payload.series.compactMap(\.sourceRef)
        guard !inputFiles.isEmpty else { return nil }
        let key = InputFilesCanonicalKey.make(from: inputFiles)
        let charts = relatedChartsGrouped[key] ?? []
        return charts.isEmpty ? nil : charts
    }

    var libraryRootURL: URL? {
        lastLibraryRootPath.isEmpty ? nil : URL(fileURLWithPath: lastLibraryRootPath)
    }

    // MARK: - Private helpers

    private func _sortedSelectedHits(_ hits: [WorkflowMeasurementSearchHit]) -> [WorkflowMeasurementSearchHit] {
        hits.sorted { ($0.measurementFilePath, $0.id) < ($1.measurementFilePath, $1.id) }
    }

    private func _runAnalysis(selectedHits: [WorkflowMeasurementSearchHit]) {
        guard !selectedHits.isEmpty else {
            analysisMessage = "Select at least one RT measurement file."
            return
        }

        analysisTask?.cancel()
        isAnalyzing = true
        analysisMessage = nil
        saveMessage = nil
        warningLog.clear()
        activePackID = nil
        analysisCapture = nil
        isDisplayRendering = false
        didDisplayRenderFail = false

        let capturedRoot = lastLibraryRootPath
        let resolver = standardResolverFactory?(capturedRoot) ?? AnalyzeRTWorkflowUseCase.libraryResolver(rootPath: capturedRoot)
        let hasStandardInput = selectedHits.contains { $0.inputRef != nil }

        let capturedTemplate = titleTemplate
        let capturedGlobalDefaults = globalPlotDefaults
        let capturedNumericDisplay = cachedSampleNumericDisplay
        let capturedWorkflowID = workflowID

        analysisTask = Task { [weak self] in
            guard let self else { return }

            // The resolver is called from this one detached task only.
            nonisolated(unsafe) let read = resolver
            let results: [RTAnalysisResult] = await Task.detached(priority: .userInitiated) { [selectedHits, capturedNumericDisplay, capturedWorkflowID] in
                let useCase = AnalyzeRTWorkflowUseCase()
                return selectedHits.flatMap { hit -> [RTAnalysisResult] in
                    let numeric = capturedNumericDisplay[hit.sampleKey] ?? [:]
                    guard hit.inputRef != nil else {
                        return [useCase.execute(hit: hit, workflowID: capturedWorkflowID, numericDisplay: numeric)]
                    }
                    return useCase.executeStandard(hit: hit, workflowID: capturedWorkflowID, numericDisplay: numeric, resolve: read)
                }
            }.value

            guard !Task.isCancelled else { return }

            // Surface per-result warnings
            for result in results where !result.warnings.isEmpty {
                for w in result.warnings {
                    self.appendWarning(source: "RT", message: w)
                }
            }

            let nonEmpty = results.filter { !$0.temperatureK.isEmpty && !$0.rxx.isEmpty }
            let emptyCount = results.count - nonEmpty.count

            self.rtResults = results
            self.cachedInputFiles = selectedHits.map { $0.inputRef?.stableID ?? $0.measurementFilePath }
            var seen = Set<String>()
            self.cachedSampleKeys = selectedHits.compactMap { seen.insert($0.sampleKey).inserted ? $0.sampleKey : nil }

            if nonEmpty.isEmpty {
                // A standard run that read nothing must not leave an earlier figure looking like its result.
                if hasStandardInput { self.tabs.clearOutputs() }
                self.analysisMessage = hasStandardInput
                    ? "No RT curve could be read: " + (results.flatMap(\.warnings).first ?? "no data")
                    : "No data found in selected RT files."
                self.isAnalyzing = false
                return
            }

            let succeeded = nonEmpty.count
            let summary: String
            if emptyCount == 0 {
                summary = "Analyzed \(succeeded) RT file(s)."
            } else {
                summary = "Analyzed \(succeeded) RT file(s); \(emptyCount) empty/failed."
            }
            self.analysisMessage = summary

            // A standard file's test temperature comes from what was just read, not from the search hit.
            if let hit = selectedHits.first {
                let conditions = hit.inputRef == nil ? hit.conditions
                    : results.first { $0.sidecarPath == hit.id }?.conditions ?? [:]
                var tokens: [String: String] = ["sample": hit.sampleBatchAndSubstrate]
                for (k, v) in capturedNumericDisplay[hit.sampleKey] ?? [:] { tokens[k] = v }
                if let testTemp = conditions["temperature"], !testTemp.isEmpty { tokens["测试温度"] = testTemp }
                self._titleTokens = tokens
            }

            // Build and render
            var renderer = RTPlotRenderer()
            renderer.workflowID = capturedWorkflowID
            renderer.titleTemplate = capturedTemplate
            renderer.titleTokens = self._titleTokens

            guard let payloads = renderer.makePayloads(results: results) else {
                self.isAnalyzing = false
                return
            }

            let tab = RTWorkbenchTab.rtCurve
            let input = self.tabs.buildPipelineInput(
                payload: payloads.displayPayload,
                globalPlotDefaults: capturedGlobalDefaults,
                policy: .clearDisplayOverridesIfSourceChanged,
                for: tab
            )
            let displayPayload = payloads.displayPayload
            let manifestPayload = payloads.manifestPayload

            self._renderRevision &+= 1
            let revision = self._renderRevision

            let pipelineOutput = await Task.detached(priority: .userInitiated) {
                try? WorkbenchRenderPipeline.render(input)
            }.value

            guard !Task.isCancelled, self._renderRevision == revision else { return }
            if let output = pipelineOutput {
                self.tabs.applyPipelineOutput(output, displayPayload: displayPayload, manifestPayload: manifestPayload, for: tab,
                                              policy: .clearDisplayOverridesIfSourceChanged)
                self.analysisCapture = Self.makeCapture(results: nonEmpty, payload: manifestPayload, libraryRootPath: capturedRoot)
                // Opening a different set of data or channels ends the explicit replace target.
                if let opened = self.openedFormalPlotTarget,
                   Set(self.analysisCapture?.inputs.map { PlotInputKey(datasetID: $0.datasetID, channelID: $0.channelID) } ?? []) != Set(opened.expectedInputs) {
                    self.openedFormalPlotTarget = nil
                }
            } else if hasStandardInput {
                self.tabs.clearOutputs()
                self.analysisMessage = "The RT figure could not be drawn."
            }

            self.commitRunTrace()
            self.isAnalyzing = false
            self.refreshRelatedCharts()
        }
    }
}
