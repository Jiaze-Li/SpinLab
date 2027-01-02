import CryptoKit
import Foundation
import Observation
import SpinLabDomain

/// Isolated state and actions for the XY Rotation workflow workspace.
///
/// Owned by `WorkbenchFeatureStore`. Views bind directly to this store. Which numbers go on which
/// plot comes from `XYRotationPlotComputation`; this store keeps display state and results.
@MainActor
@Observable
final class XYRotationWorkspaceStore {

    // MARK: - Search / Selection bridge

    var cachedSearchResults: [WorkflowMeasurementSearchHit] = []
    /// Injected by WorkbenchFeatureStore; typed protocol reference to WorkbenchSelectionRuntime.
    @ObservationIgnored weak var selectionReading: (any SelectionReading)?

    // MARK: - Analysis output

    // Internal setter is kept for boundary-test seeding; production mutation should stay inside analysis lifecycle paths.
    var ingestionResult: XYRotationIngestionResult?
    private(set) var isAnalyzing: Bool = false
    var analysisMessage: String?
    @ObservationIgnored var packRestoreErrorMessage: String? = nil

    /// Cleared on `clearPlot()` and at analysis start.
    /// Preferred over `analysisMessage` (analysis status) for save status display.
    var saveMessage: String?

    // MARK: - Multi-tab render state (shell capability)

    var tabs = TabRenderManager<XYRotationWorkbenchTab>(defaultTab: .combined)
    var globalPlotDefaults: [String: String] = [:]
    var displayUnitSettings = WorkbenchDisplayUnitSettings()

    // MARK: - Rendered plot (non-tab state)

    var currentRunTrace: WorkbenchRunTraceProjection?

    // MARK: - Warning log

    var warningLog: WorkbenchWarningLog = WorkbenchWarningLog()

    // MARK: - Plot controls (workflow-specific)

    var minGapFraction: Double = 0.3
    var centerBaseline: Bool = false
    var linearDetrend: Bool = false
    var showAuxiliaryLine180: Bool = false
    var titleTemplate: String = "#tab #device #sample"
    var phiOffsetOverrides: [String: Double] = [:]

    // MARK: - Cached data for title template + persistence prep

    var cachedSampleNumericDisplay: [String: [String: String]] = [:]
    @ObservationIgnored private(set) var cachedInputFiles: [String] = []
    @ObservationIgnored private(set) var cachedSampleKeys: [String] = []
    @ObservationIgnored private var _titleTokens: [String: String] = [:]

    // MARK: - Library root

    let libraryLink: WorkbenchLibraryLink

    // cachedManifestPayloads now managed by tabs (TabRenderManager)

    // MARK: - Analysis Pack (vault integration)

    @ObservationIgnored var vault: AnalysisVault?
    var activePackID: AnalysisPack.ID?

    // MARK: - Environment

    let workflowID: String

    init(workflowID: String, env: WorkbenchEnvironment = .live) {
        self.workflowID = workflowID
        self.libraryLink = WorkbenchLibraryLink()
    }

    // MARK: - Private

    @ObservationIgnored var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var _renderRevision: UInt64 = 0

    deinit {
        analysisTask?.cancel()
    }

    // MARK: - Computation settings

    /// The computation's settings from current store state. Display/control state (title, axis,
    /// tick, series-label overrides, legend, chart style) is not part of it — it's applied by
    /// `TabRenderManager.buildPipelineInput` when the store assembles the render `Input`.
    private func _computationSettings() -> XYRotationPlotComputation.Settings {
        XYRotationPlotComputation.Settings(
            workflowID: workflowID,
            minGapFraction: minGapFraction,
            centerBaseline: centerBaseline,
            linearDetrend: linearDetrend,
            phiOffsetOverrides: phiOffsetOverrides,
            titleTemplate: titleTemplate,
            titleTokens: _titleTokens,
            displayUnits: displayUnitSettings.units
        )
    }

    /// Extra styleParams the shared pipeline doesn't know about (grid/legend/tick/axis
    /// overrides are all applied by `buildPipelineInput`).
    private var _extraStyleParams: [String: String] {
        showAuxiliaryLine180 ? ["auxVerticalX": "180"] : [:]
    }

    // MARK: - Rerender (style-only, no re-parse)

    func updatePhiOffset(sweepID: String, offset: Double) {
        phiOffsetOverrides[sweepID] = offset
        rerenderForStyleChange()
    }

    func rerenderForStyleChange() {
        PerfCounters.renderCalls += 1
        print("[PERF][count] render workspace=XYRotation tab=\(tabs.activeTab) count=\(PerfCounters.renderCalls)")
        guard let ingestion = ingestionResult else { return }
        let tab = tabs.activeTab
        let tabState = tabs.displayStateSnapshot(for: tab)

        if tab == .combined {
            _renderRevision &+= 1
            _rerenderCombinedTab(ingestion: ingestion, revision: _renderRevision)
            return
        }

        guard let render = XYRotationPlotComputation.plotData(
            tab, ingestion: ingestion, settings: _computationSettings(),
            seriesOrder: tabState.seriesOrder, hiddenSeriesKeys: tabState.hiddenSeriesKeys
        ) else { return }

        let input = tabs.buildPipelineInput(
            payload: render.displayPayload,
            baseOptions: render.baseOptions,
            globalPlotDefaults: globalPlotDefaults,
            extraStyleParams: _extraStyleParams,
            for: tab
        )

        _renderRevision &+= 1
        let revision = _renderRevision
        let displayWarnings = render.warnings

        Task.detached(priority: .userInitiated) { [weak self] in
            let output = try? WorkbenchRenderPipeline.render(input)
            await MainActor.run { [weak self] in
                guard let self, self._renderRevision == revision else { return }
                guard let output else { return }
                self.tabs.setOutput(
                    TabRenderOutput(
                        imageData: output.imageData,
                        pdfData: output.pdfData,
                        layout: output.layout,
                        manifestPayload: render.manifestPayload,
                        displayPayload: render.displayPayload,
                        resolvedPresentations: TabRenderManager<XYRotationWorkbenchTab>.resolvedPresentations(from: output)
                    ),
                    for: tab
                )
                for warning in output.warnings + displayWarnings {
                    self.appendWarning(source: "Render", message: warning)
                }
            }
        }
    }

    func clearPlot() {
        analysisTask?.cancel()
        analysisTask = nil
        ingestionResult = nil
        currentRunTrace = nil
        isAnalyzing = false
        analysisMessage = nil
        saveMessage = nil
        _titleTokens = [:]
        warningLog.clear()
        activePackID = nil
        cachedSampleKeys = []
        cachedInputFiles = []
        tabs.clearAll()
    }

    // MARK: - Pack snapshots

    func buildPackConfig() -> XYRotationPackConfig {
        let splitOverrides = WorkbenchChartStyle.splitGlobalPlotDefaults(from: tabs.chartStyleOverrides)
        let searchContext = AnalysisPackSearchContext(
            cachedSearchResults: cachedSearchResults,
            selectionReading: selectionReading,
            workflowID: workflowID
        )
        return XYRotationPackConfig(
            phiOffsetOverrides: phiOffsetOverrides,
            centerBaseline: centerBaseline,
            linearDetrend: linearDetrend,
            activeTab: tabs.activeTab.rawValue,
            titleTemplate: titleTemplate,
            minGapFraction: minGapFraction,
            showPlotGrid: tabs.showPlotGrid,
            showAuxiliaryLine180: showAuxiliaryLine180,
            legendAnchor: tabs.legendAnchor,
            seriesRenderMode: tabs.seriesRenderMode,
            chartStyleOverrides: splitOverrides.local,
            tabStates: tabs.snapshotStates(keyFor: { $0.rawValue }),
            cachedSearchResults: searchContext.cachedSearchResults,
            selectedSearchResultIDs: searchContext.selectedSearchResultIDs,
            searchQueryText: ""   // filled by caller at WorkbenchFeatureStore level
        )
    }

    func buildPackResult() -> XYRotationPackResult {
        XYRotationPackResult(
            ingestionResult: ingestionResult!
        )
    }

    func autoPackLabel() -> String {
        cachedSearchPackLabel(device: ingestionResult?.device)
    }

    /// Renders the combined vertical `R_xx` + optional `R_xy` tab, keeping each panel bound to its own tab state.
    private func _rerenderCombinedTab(ingestion: XYRotationIngestionResult, revision: UInt64) {
        let settings = _computationSettings()
        let rxxState = tabs.displayStateSnapshot(for: .rxxVsPhi)
        let rxyState = tabs.displayStateSnapshot(for: .rxyVsPhi)
        guard let combined = XYRotationPlotComputation.combinedPlotData(
            ingestion: ingestion,
            settings: settings,
            rxxSeriesOrder: rxxState.seriesOrder,
            rxxHiddenSeriesKeys: rxxState.hiddenSeriesKeys,
            rxySeriesOrder: rxyState.seriesOrder,
            rxyHiddenSeriesKeys: rxyState.hiddenSeriesKeys
        ) else { return }
        let rxxData = combined.rxx
        let rxyData = combined.rxy

        let rxxInput = tabs.buildPipelineInput(
            payload: rxxData.displayPayload,
            baseOptions: rxxData.baseOptions,
            globalPlotDefaults: globalPlotDefaults,
            extraStyleParams: _extraStyleParams,
            for: .rxxVsPhi
        )
        let rxyInput: WorkbenchRenderPipeline.Input? = rxyData.map { data in
            tabs.buildPipelineInput(
                payload: data.displayPayload,
                baseOptions: data.baseOptions,
                globalPlotDefaults: globalPlotDefaults,
                extraStyleParams: _extraStyleParams,
                for: .rxyVsPhi
            )
        }
        let displayWarnings = rxxData.warnings + (rxyData?.warnings ?? [])

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let topOut = try? WorkbenchRenderPipeline.render(rxxInput) else { return }
            let botOut = rxyInput.flatMap { try? WorkbenchRenderPipeline.render($0) }
            let topPanel = WorkbenchMultiPanelRenderer.Panel(
                payload: topOut.displayPayload,
                options: rxxData.baseOptions,
                style: WorkbenchChartStyle.from(styleParams: topOut.displayPayload.styleParams),
                layout: topOut.layout
            )
            let botPanel = botOut.flatMap { out in
                rxyData.map { data in
                    WorkbenchMultiPanelRenderer.Panel(
                        payload: out.displayPayload,
                        options: data.baseOptions,
                        style: WorkbenchChartStyle.from(styleParams: out.displayPayload.styleParams),
                        layout: out.layout
                    )
                }
            }
            guard let multi = try? WorkbenchMultiPanelRenderer.renderVertical(top: topPanel, bottom: botPanel) else { return }
            let combinedLayout: WorkbenchPlotLayout = {
                var copy = topOut.layout
                copy.rendererSize = multi.totalSize
                return copy
            }()
            let warnings = topOut.warnings + (botOut?.warnings ?? []) + displayWarnings
            await MainActor.run { [weak self] in
                guard let self, self._renderRevision == revision else { return }
                let rxxPresentations = TabRenderManager<XYRotationWorkbenchTab>.resolvedPresentations(from: topOut)
                self.tabs.setOutput(
                    TabRenderOutput(
                        imageData: multi.imageData,
                        pdfData: multi.pdfData,
                        layout: combinedLayout,
                        manifestPayload: rxxData.manifestPayload,
                        displayPayload: rxxData.displayPayload,
                        resolvedPresentations: rxxPresentations
                    ),
                    for: .combined
                )
                self.tabs.setOutput(
                    TabRenderOutput(
                        imageData: topOut.imageData,
                        pdfData: topOut.pdfData,
                        layout: topOut.layout,
                        manifestPayload: rxxData.manifestPayload,
                        displayPayload: rxxData.displayPayload,
                        resolvedPresentations: rxxPresentations
                    ),
                    for: .rxxVsPhi
                )
                if let botOut, let rxyData {
                    self.tabs.setOutput(
                        TabRenderOutput(
                            imageData: botOut.imageData,
                            pdfData: botOut.pdfData,
                            layout: botOut.layout,
                            manifestPayload: rxyData.manifestPayload,
                            displayPayload: rxyData.displayPayload,
                            resolvedPresentations: TabRenderManager<XYRotationWorkbenchTab>.resolvedPresentations(from: botOut)
                        ),
                        for: .rxyVsPhi
                    )
                }
                for warning in warnings {
                    self.appendWarning(source: "Render", message: warning)
                }
            }
        }
    }

    /// Re-renders all tabs after loadPack.
    private func _rerenderAllTabs() {
        guard let ingestion = ingestionResult else { return }
        let settings = _computationSettings()

        _renderRevision &+= 1
        let revision = _renderRevision

        _rerenderCombinedTab(ingestion: ingestion, revision: revision)

        for tab in XYRotationWorkbenchTab.allCases where tab != .combined {
            let tabState = tabs.displayStateSnapshot(for: tab)
            if tab == .combined {
            _renderRevision &+= 1
            _rerenderCombinedTab(ingestion: ingestion, revision: _renderRevision)
            return
        }

        guard let render = XYRotationPlotComputation.plotData(
                tab, ingestion: ingestion, settings: settings,
                seriesOrder: tabState.seriesOrder, hiddenSeriesKeys: tabState.hiddenSeriesKeys
            ) else { continue }

            let input = tabs.buildPipelineInput(
                payload: render.displayPayload,
                baseOptions: render.baseOptions,
                globalPlotDefaults: globalPlotDefaults,
                extraStyleParams: _extraStyleParams,
                for: tab
            )
            let displayWarnings = render.warnings

            Task.detached(priority: .userInitiated) { [weak self] in
                let output = try? WorkbenchRenderPipeline.render(input)
                await MainActor.run { [weak self] in
                    guard let self, self._renderRevision == revision else { return }
                    guard let output else { return }
                    self.tabs.setOutput(
                        TabRenderOutput(
                            imageData: output.imageData,
                            pdfData: output.pdfData,
                            layout: output.layout,
                            manifestPayload: render.manifestPayload,
                            displayPayload: render.displayPayload,
                            resolvedPresentations: TabRenderManager<XYRotationWorkbenchTab>.resolvedPresentations(from: output)
                        ),
                        for: tab
                    )
                    for warning in output.warnings + displayWarnings {
                        self.appendWarning(source: "Render", message: warning)
                    }
                }
            }
        }
    }
}

// MARK: - WorkbenchCartesianXYPlottingStore

extension XYRotationWorkspaceStore: WorkbenchCartesianXYPlottingStore {
}

// MARK: - AnalysisPackProviding conformance

extension XYRotationWorkspaceStore: AnalysisPackProviding, PackRestoreFailureReporting {
    typealias PackConfig = XYRotationPackConfig
    typealias PackResult = XYRotationPackResult

    var hasAnalysisResult: Bool { ingestionResult != nil }

    func cancelInflightWork() {
        analysisTask?.cancel(); analysisTask = nil
        isAnalyzing = false
    }

    func restoreFromPack(config: XYRotationPackConfig, result: XYRotationPackResult,
                         pack: AnalysisPack,
                         restoreSearchState: @escaping ([WorkflowMeasurementSearchHit], String) -> Void,
                         seedSelection: @escaping (Set<String>, [WorkflowMeasurementSearchHit]) -> Void) {
        packRestoreErrorMessage = nil
        // Restore analysis params
        phiOffsetOverrides = config.phiOffsetOverrides
        centerBaseline = config.centerBaseline
        linearDetrend = config.linearDetrend
        showAuxiliaryLine180 = config.showAuxiliaryLine180

        // Restore display settings
        if let tab = XYRotationWorkbenchTab(rawValue: config.activeTab) {
            tabs.activeTab = tab
        }
        titleTemplate = config.titleTemplate
        minGapFraction = config.minGapFraction
        tabs.showPlotGrid = config.showPlotGrid
        tabs.legendAnchor = config.legendAnchor
        tabs.seriesRenderMode = config.seriesRenderMode
        let splitOverrides = WorkbenchChartStyle.splitGlobalPlotDefaults(from: config.chartStyleOverrides)
        if !splitOverrides.global.isEmpty { globalPlotDefaults = splitOverrides.global }
        tabs.chartStyleOverrides = splitOverrides.local

        // Restore per-tab states from pack
        tabs.restoreStates(config.tabStates) { XYRotationWorkbenchTab(rawValue: $0) }

        // Restore search selection state
        cachedSearchResults = config.cachedSearchResults
        seedSelection(Set(config.selectedSearchResultIDs), config.cachedSearchResults)

        // Restore results
        ingestionResult = result.ingestionResult

        // Build title tokens from restored search results
        if let hit = config.cachedSearchResults.first {
            _titleTokens = XYRotationPlotComputation.titleTokens(
                hit: hit, numericDisplay: cachedSampleNumericDisplay[hit.sampleKey] ?? [:]
            )
        } else {
            _titleTokens = [:]
        }

        // Restore cached persistence state from pack
        cachedInputFiles = pack.filePaths
        cachedSampleKeys = pack.sampleKeys

        adoptLibraryRootIfUnset(from: vault)

        // Bridge: restore search results into WorkbenchFeatureStore
        restoreSearchState(config.cachedSearchResults, config.searchQueryText)

        // Re-render all tabs
        _rerenderAllTabs()
    }
}

// MARK: - WorkbenchWorkspaceProviding conformance

extension XYRotationWorkspaceStore: WorkbenchWorkspaceProviding {

    func buildRunTrace() -> WorkbenchRunTraceProjection? {
        guard !cachedInputFiles.isEmpty else { return nil }
        // Reuse the axis mapping the active tab's renderer already produced, rather than
        // reconstructing an ambiguous workflow-level fallback — Rxx and Rxy are distinct
        // physical quantities and the tab payload already knows which one is active.
        let axisMapping = tabs.activeOutput.manifestPayload?.axisMapping ?? WorkbenchAxisMapping(
            xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .angleOffset),
            yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(
                for: tabs.activeTab == .rxyVsPhi ? .rxy : .rxx
            )
        )
        return WorkbenchRunTraceProjection(
            runID: UUID().uuidString,
            workflowID: workflowID,
            inputFiles: cachedInputFiles,
            axisMapping: axisMapping,
            semanticParams: ["sweeps": "\(ingestionResult?.sweeps.count ?? 0)"],
            outputImagePath: "",
            generatedAt: Date()
        )
    }

    func runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot) {
        let selectedHits = selectedHitsSnapshot.selectedHits.sorted { $0.sweepKey < $1.sweepKey }
        guard !selectedHits.isEmpty else {
            analysisMessage = "No files selected."
            return
        }

        // Build title tokens from representative hit
        if let hit = selectedHits.first {
            _titleTokens = XYRotationPlotComputation.titleTokens(
                hit: hit, numericDisplay: cachedSampleNumericDisplay[hit.sampleKey] ?? [:]
            )
        }

        // Settings for payload construction (workflowID/stacking/detrend/phi-offset —
        // no display/control state; that's applied later via TabRenderManager).
        let settings = _computationSettings()
        let capturedOrderRxx = tabs.state(for: .rxxVsPhi).seriesOrder
        let capturedOrderRxy = tabs.state(for: .rxyVsPhi).seriesOrder
        let capturedHiddenRxx = tabs.state(for: .rxxVsPhi).hiddenSeriesKeys
        let capturedHiddenRxy = tabs.state(for: .rxyVsPhi).hiddenSeriesKeys

        analysisTask?.cancel()
        isAnalyzing = true
        analysisMessage = nil
        saveMessage = nil
        // Not tabs.clearOutputs(): that also wipes the source-identity tracker preparedDisplayState
        // relies on below to detect a source change.
        tabs.clearOutputPreservingSourceIdentity(for: .combined)
        tabs.clearOutputPreservingSourceIdentity(for: .rxxVsPhi)
        tabs.clearOutputPreservingSourceIdentity(for: .rxyVsPhi)
        _renderRevision &+= 1  // invalidate any in-flight rerenders

        let capturedNumericDisplay = cachedSampleNumericDisplay

        let rootPath = lastLibraryRootPath
        analysisTask = Task { [weak self] in
            guard let self else { return }

            // Stage 1 (detached): ingestion + manifest/display payload assembly only.
            // Display/control overrides are not yet applied.
            let (result, rxxData, rxyData) = await Task.detached(priority: .userInitiated) {
                () -> (XYRotationIngestionResult, XYRotationPlotComputation.PlotData?, XYRotationPlotComputation.PlotData?) in
                let result = XYRotationPlotComputation.ingest(hits: selectedHits, rootPath: rootPath, numericDisplayBySample: capturedNumericDisplay)
                let rxxData = XYRotationPlotComputation.freshPlotData(
                    .rxxVsPhi, ingestion: result, settings: settings,
                    seriesOrder: capturedOrderRxx, hiddenSeriesKeys: capturedHiddenRxx
                )
                let rxyData = XYRotationPlotComputation.freshPlotData(
                    .rxyVsPhi, ingestion: result, settings: settings,
                    seriesOrder: capturedOrderRxy, hiddenSeriesKeys: capturedHiddenRxy
                )
                return (result, rxxData, rxyData)
            }.value

            guard !Task.isCancelled else { return }

            // Stage 2 (main actor): resolve .clearDisplayOverridesIfSourceChanged through
            // TabRenderManager, keyed off the canonical manifest payload (not the stacked/
            // hidden-filtered display payload — its series count shifts with hidden-series
            // state, which must never be mistaken for a real source change), then assemble
            // each tab's render Input from the display payload via buildPipelineInput.
            var rxxInput: WorkbenchRenderPipeline.Input?
            if let rxxData {
                let key = WorkbenchChartIdentity.makeSourceIdentityKey(from: rxxData.manifestPayload)
                let prepared = self.tabs.preparedDisplayState(for: .rxxVsPhi, sourceIdentityKey: key, policy: .clearDisplayOverridesIfSourceChanged)
                rxxInput = self.tabs.buildPipelineInput(
                    payload: rxxData.displayPayload,
                    baseOptions: rxxData.baseOptions,
                    globalPlotDefaults: self.globalPlotDefaults,
                    extraStyleParams: self._extraStyleParams,
                    tabState: prepared,
                    showPlotGrid: self.tabs.showPlotGrid,
                    seriesRenderMode: self.tabs.seriesRenderMode,
                    chartStyleOverrides: self.tabs.chartStyleOverrides,
                    legendAnchor: self.tabs.legendAnchor,
                    for: .rxxVsPhi
                )
            }
            var rxyInput: WorkbenchRenderPipeline.Input?
            if let rxyData {
                let key = WorkbenchChartIdentity.makeSourceIdentityKey(from: rxyData.manifestPayload)
                let prepared = self.tabs.preparedDisplayState(for: .rxyVsPhi, sourceIdentityKey: key, policy: .clearDisplayOverridesIfSourceChanged)
                rxyInput = self.tabs.buildPipelineInput(
                    payload: rxyData.displayPayload,
                    baseOptions: rxyData.baseOptions,
                    globalPlotDefaults: self.globalPlotDefaults,
                    extraStyleParams: self._extraStyleParams,
                    tabState: prepared,
                    showPlotGrid: self.tabs.showPlotGrid,
                    seriesRenderMode: self.tabs.seriesRenderMode,
                    chartStyleOverrides: self.tabs.chartStyleOverrides,
                    legendAnchor: self.tabs.legendAnchor,
                    for: .rxyVsPhi
                )
            }

            // Stage 3 (detached): pixel rendering — CPU-heavy, kept off the main actor.
            let rendered = await Task.detached(priority: .userInitiated) {
                () -> (WorkbenchRenderPipeline.Output?, WorkbenchRenderPipeline.Output?, (imageData: Data, pdfData: Data, totalSize: CGSize)?, [String]) in
                let rxxOutput: WorkbenchRenderPipeline.Output? = rxxInput.flatMap { try? WorkbenchRenderPipeline.render($0) }
                let rxyOutput: WorkbenchRenderPipeline.Output? = rxyInput.flatMap { try? WorkbenchRenderPipeline.render($0) }
                var combinedResult: (imageData: Data, pdfData: Data, totalSize: CGSize)?
                if let rxxOutput, let rxxData {
                    let topPanel = WorkbenchMultiPanelRenderer.Panel(
                        payload: rxxOutput.displayPayload,
                        options: rxxData.baseOptions,
                        style: WorkbenchChartStyle.from(styleParams: rxxOutput.displayPayload.styleParams),
                        layout: rxxOutput.layout
                    )
                    let botPanel = rxyOutput.flatMap { out in
                        rxyData.map { d in
                            WorkbenchMultiPanelRenderer.Panel(
                                payload: out.displayPayload,
                                options: d.baseOptions,
                                style: WorkbenchChartStyle.from(styleParams: out.displayPayload.styleParams),
                                layout: out.layout
                            )
                        }
                    }
                    combinedResult = try? WorkbenchMultiPanelRenderer.renderVertical(top: topPanel, bottom: botPanel)
                }
                // Deduplicate pipeline + planner warnings from both tabs
                let pipelineWarnings = Array(Set(
                    (rxxOutput?.warnings ?? []) + (rxxData?.warnings ?? []) +
                    (rxyOutput?.warnings ?? []) + (rxyData?.warnings ?? [])
                ))
                return (rxxOutput, rxyOutput, combinedResult, pipelineWarnings)
            }.value

            let (rxxOutput, rxyOutput, combinedResult, pipelineWarnings) = rendered
            guard !Task.isCancelled else { return }

            self.ingestionResult = result
            let rxxPayload = rxxData?.manifestPayload
            let rxyPayload = rxyData?.manifestPayload
            let rxxPresentations = rxxOutput.map { TabRenderManager<XYRotationWorkbenchTab>.resolvedPresentations(from: $0) } ?? []
            let rxyPresentations = rxyOutput.map { TabRenderManager<XYRotationWorkbenchTab>.resolvedPresentations(from: $0) } ?? []
            var combinedLayout = rxxOutput?.layout
            if let totalSize = combinedResult?.totalSize { combinedLayout?.rendererSize = totalSize }
            self.tabs.setOutput(TabRenderOutput(imageData: combinedResult?.imageData, pdfData: combinedResult?.pdfData, layout: combinedLayout, manifestPayload: rxxPayload, displayPayload: rxxData?.displayPayload, resolvedPresentations: rxxPresentations), for: .combined, policy: .clearDisplayOverridesIfSourceChanged)
            self.tabs.setOutput(TabRenderOutput(imageData: rxxOutput?.imageData, pdfData: rxxOutput?.pdfData, layout: rxxOutput?.layout, manifestPayload: rxxPayload, displayPayload: rxxData?.displayPayload, resolvedPresentations: rxxPresentations), for: .rxxVsPhi, policy: .clearDisplayOverridesIfSourceChanged)
            self.tabs.setOutput(TabRenderOutput(imageData: rxyOutput?.imageData, pdfData: rxyOutput?.pdfData, layout: rxyOutput?.layout, manifestPayload: rxyPayload, displayPayload: rxyData?.displayPayload, resolvedPresentations: rxyPresentations), for: .rxyVsPhi, policy: .clearDisplayOverridesIfSourceChanged)

            let sweepCount = result.sweeps.count
            self.analysisMessage = "Analyzed \(sweepCount) angle-sweep file(s)."

            for w in result.warnings {
                self.appendWarning(source: "Ingestion", message: w)
            }

            for w in pipelineWarnings {
                self.appendWarning(source: "Legend", message: w)
            }

            // Snapshot for persistence
            self.cachedInputFiles = selectedHits.map(\.sweepKey)
            self.cachedSampleKeys = Array(Set(selectedHits.map(\.sampleKey))).sorted()

            self.commitRunTrace()

            self.isAnalyzing = false
        }
    }
}
