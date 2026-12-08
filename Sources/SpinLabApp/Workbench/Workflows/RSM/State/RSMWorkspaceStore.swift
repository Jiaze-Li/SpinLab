import Foundation
import Observation
import SpinLabDomain

// MARK: - Pack types (Gate H4: RSM pack/restore runtime integration)

struct RSMPackConfig: Codable, SearchQueryTextInjectable {
    var packState: RSMPackState
    var displayState: HeatmapTabRenderState
    var cachedSearchResults: [WorkflowMeasurementSearchHit] = []
    var searchQueryText: String = ""
    /// Selected-hit IDs (v5.5.9+). Restored through the same reconciliation path as the other
    /// five workflows. Absent on legacy RSM packs — decodes to `[]`, matching RSM's prior
    /// behavior of never restoring a selection.
    var selectedSearchResultIDs: [String] = []
    /// The hit that was actually analyzed. Title tokens bind to it, never to the search list's
    /// first entry. Additive: packs without it fall back to matching the pack's source file.
    var analyzedHit: WorkflowMeasurementSearchHit? = nil
    /// Numeric template values (#氧压 …) of the analyzed hit, frozen at analysis time so they do
    /// not depend on the search cache. Additive: absent on older packs.
    var analyzedNumericDisplay: [String: String]? = nil

    init(
        packState: RSMPackState,
        displayState: HeatmapTabRenderState,
        cachedSearchResults: [WorkflowMeasurementSearchHit] = [],
        searchQueryText: String = "",
        selectedSearchResultIDs: [String] = [],
        analyzedHit: WorkflowMeasurementSearchHit? = nil,
        analyzedNumericDisplay: [String: String]? = nil
    ) {
        self.analyzedHit = analyzedHit
        self.analyzedNumericDisplay = analyzedNumericDisplay
        self.packState = packState
        self.displayState = displayState
        self.cachedSearchResults = cachedSearchResults
        self.searchQueryText = searchQueryText
        self.selectedSearchResultIDs = selectedSearchResultIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        packState = try c.decode(RSMPackState.self, forKey: .packState)
        displayState = try c.decode(HeatmapTabRenderState.self, forKey: .displayState)
        cachedSearchResults = try c.decodeIfPresent([WorkflowMeasurementSearchHit].self, forKey: .cachedSearchResults) ?? []
        searchQueryText = try c.decodeIfPresent(String.self, forKey: .searchQueryText) ?? ""
        selectedSearchResultIDs = try c.decodeIfPresent([String].self, forKey: .selectedSearchResultIDs) ?? []
        analyzedHit = try c.decodeIfPresent(WorkflowMeasurementSearchHit.self, forKey: .analyzedHit)
        analyzedNumericDisplay = try c.decodeIfPresent([String: String].self, forKey: .analyzedNumericDisplay)
    }
}

struct RSMPackResult: Codable {}

// MARK: - RSMWorkspaceStore

/// Workspace store for the RSM (Reciprocal Space Map) workflow.
///
/// Wires RSMDataParser → RSMHeatmapPayloadBuilder → HeatmapRenderPipeline → WorkbenchPlotCanvas.
/// Single-file workflow: the first selected hit is used.
/// layout passed to WorkbenchPlotCanvas is always nil — heatmap V1 has no hit-testing.
@MainActor
@Observable
final class RSMWorkspaceStore: WorkbenchSaveCoordinating {

    // MARK: - Search / Selection bridge

    var cachedSearchResults: [WorkflowMeasurementSearchHit] = []
    @ObservationIgnored weak var selectionReading: (any SelectionReading)?

    // MARK: - Analysis state

    private(set) var parsedDataset: CanonicalRSMDataset?
    private(set) var isAnalyzing: Bool = false
    var analysisMessage: String?
    var saveMessage: String?
    @ObservationIgnored var packRestoreErrorMessage: String? = nil

    // MARK: - View selection (HL / KL / HK)

    var activeView: RSMView = .hl

    // MARK: - Render output

    private(set) var renderedImageData: Data?
    /// Vector PDF artifact rendered from the same payload/layout as `renderedImageData`.
    private(set) var renderedPdfData: Data?

    // MARK: - Warnings / trace

    var warningLog: WorkbenchWarningLog = WorkbenchWarningLog()
    var currentRunTrace: WorkbenchRunTraceProjection?

    // MARK: - Heatmap display state (Plot System-owned, persisted in pack)

    var heatmapDisplayState: HeatmapTabRenderState = .init()
    /// Shared font defaults mirrored from the workbench. Not part of pack state.
    var globalPlotDefaults: [String: String] = [:]

    // MARK: - Identity

    let workflowID: String

    init(workflowID: String) {
        self.workflowID = workflowID
    }

    // MARK: - Pack / persistence stubs

    @ObservationIgnored var vault: AnalysisVault?
    var activePackID: AnalysisPack.ID?
    private(set) var persistenceOutcome: PersistenceOutcome?

    // MARK: - Context

    var lastLibraryRootPath: String = ""
    var cachedSampleNumericDisplay: [String: [String: String]] = [:]
    /// The hit that was actually analyzed (not the search list's first entry): title tokens bind to it.
    var analyzedHit: WorkflowMeasurementSearchHit?
    var analyzedNumericDisplay: [String: String]?

    // MARK: - Internal

    @ObservationIgnored private(set) var cachedInputFiles: [String] = []
    @ObservationIgnored private(set) var cachedSampleKeys: [String] = []
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var _renderRevision: UInt64 = 0

    deinit { analysisTask?.cancel() }

    // MARK: - WorkbenchSaveCoordinating

    func refreshRelatedCharts() {}

    func applyPersistenceOutcome(_ outcome: PersistenceOutcome) {
        persistenceOutcome = outcome
    }

    // MARK: - Core

    func rerenderForStyleChange() {
        guard let dataset = parsedDataset else { return }
        _rerenderHeatmap(dataset: dataset)
    }

    func updateHeatmapColorScaleMode(_ mode: HeatmapColorScaleMode) {
        guard heatmapDisplayState.colorScaleMode != mode else { return }
        heatmapDisplayState.colorScaleMode = mode
        rerenderForStyleChange()
    }

    /// Display-only. Nearest stays the scientifically safer default; Bilinear 2x is an
    /// opt-in for smoother publication/export renders. Never touches CanonicalRSMDataset,
    /// the parser, or the stored raw grid.
    func updateHeatmapInterpolationMode(_ mode: HeatmapInterpolationMode) {
        guard heatmapDisplayState.interpolationMode != mode else { return }
        heatmapDisplayState.interpolationMode = mode
        rerenderForStyleChange()
    }

    func updateHeatmapTitle(_ title: String) {
        guard heatmapDisplayState.titleOverride != title else { return }
        heatmapDisplayState.titleOverride = title
        rerenderForStyleChange()
    }

    func updateHeatmapTitleTemplate(_ template: String) {
        guard heatmapDisplayState.titleTemplate != template else { return }
        heatmapDisplayState.titleTemplate = template
        rerenderForStyleChange()
    }

    func updateHeatmapXAxisLabel(_ label: String) {
        guard heatmapDisplayState.xLabelOverride != label else { return }
        heatmapDisplayState.xLabelOverride = label
        rerenderForStyleChange()
    }

    func updateHeatmapYAxisLabel(_ label: String) {
        guard heatmapDisplayState.yLabelOverride != label else { return }
        heatmapDisplayState.yLabelOverride = label
        rerenderForStyleChange()
    }

    func updateHeatmapZLabel(_ label: String) {
        guard heatmapDisplayState.zLabelOverride != label else { return }
        heatmapDisplayState.zLabelOverride = label
        rerenderForStyleChange()
    }

    func updateHeatmapShowColorbar(_ isShown: Bool) {
        guard heatmapDisplayState.showColorbar != isShown else { return }
        heatmapDisplayState.showColorbar = isShown
        rerenderForStyleChange()
    }

    func updateHeatmapShowTitle(_ isShown: Bool) {
        guard heatmapDisplayState.showTitle != isShown else { return }
        heatmapDisplayState.showTitle = isShown
        rerenderForStyleChange()
    }

    func updateHeatmapXTickCount(_ count: Int) {
        let clamped = PlotTickConfiguration.clamp(count)
        guard heatmapDisplayState.xTickCount != clamped else { return }
        heatmapDisplayState.xTickCount = clamped
        rerenderForStyleChange()
    }

    func updateHeatmapYTickCount(_ count: Int) {
        let clamped = PlotTickConfiguration.clamp(count)
        guard heatmapDisplayState.yTickCount != clamped else { return }
        heatmapDisplayState.yTickCount = clamped
        rerenderForStyleChange()
    }

    func updateHeatmapZDomainState(_ state: HeatmapZDomainState) {
        guard heatmapDisplayState.zDomainState != state else { return }
        heatmapDisplayState.zDomainState = state
        rerenderForStyleChange()
    }

    func clearPlot() {
        analysisTask?.cancel()
        analysisTask = nil
        parsedDataset = nil
        renderedImageData = nil
        renderedPdfData = nil
        currentRunTrace = nil
        isAnalyzing = false
        analysisMessage = nil
        saveMessage = nil
        warningLog.clear()
        activePackID = nil
        persistenceOutcome = nil
        cachedInputFiles = []
        cachedSampleKeys = []
        analyzedHit = nil
        analyzedNumericDisplay = nil
    }

    func clearResults() {
        cachedSearchResults = []
        cachedSampleNumericDisplay = [:]
    }

    func persistToLibrary(onComplete: (() -> Void)? = nil) {
        guard let png = renderedImageData else {
            saveMessage = "No chart to save. Run analysis first."
            return
        }
        guard !cachedSampleKeys.isEmpty else {
            saveMessage = "No sample keys. Run analysis first."
            return
        }
        let view = activeView
        let displayState = heatmapRenderState(heatmapDisplayState, hit: analyzedHit, numeric: titleNumericDisplay)
        let title = displayState.titleOverride.isEmpty
            ? (parsedDataset?.title ?? view.rawValue.uppercased())
            : displayState.titleOverride
        let xLabel = displayState.xLabelOverride.isEmpty ? view.xLabel : displayState.xLabelOverride
        let yLabel = displayState.yLabelOverride.isEmpty ? view.yLabel : displayState.yLabelOverride
        let zLabel = displayState.zLabelOverride.isEmpty
            ? Self.publicationZLabel(for: parsedDataset?.detectorColumnName ?? "")
            : displayState.zLabelOverride
        let projection = RSMSaveProjection(
            workflowID: workflowID,
            title: title,
            activeView: view,
            detectorColumnName: parsedDataset?.detectorColumnName ?? "",
            xLabel: xLabel,
            yLabel: yLabel,
            zLabel: zLabel,
            sourceFileIdentity: cachedInputFiles.first,
            semanticParams: ["view": view.rawValue]
        )
        executeRSMSave(
            input: SaveRSMChartInput(
                png: png,
                projection: projection,
                sampleKeys: cachedSampleKeys,
                libraryRootPath: lastLibraryRootPath
            ),
            onComplete: onComplete
        )
    }

    // MARK: - Private render

    private func _rerenderHeatmap(dataset: CanonicalRSMDataset) {
        let view = activeView
        let displayState = heatmapRenderState(heatmapDisplayState, hit: analyzedHit, numeric: titleNumericDisplay)
        let styleDefaults = globalPlotDefaults
        let capturedWorkflowID = workflowID
        _renderRevision &+= 1
        let revision = _renderRevision

        Task.detached(priority: .userInitiated) {
            let result: Result<(Data, Data), Error>
            do {
                let payload = try Self.buildHeatmapPayload(
                    from: dataset,
                    workflowID: capturedWorkflowID,
                    view: view,
                    displayState: displayState,
                    title: dataset.title
                )
                let output = try Self.renderHeatmap(
                    payload: payload,
                    displayState: displayState,
                    globalPlotDefaults: styleDefaults
                )
                result = .success((output.imageData, output.pdfData))
            } catch {
                result = .failure(error)
            }

            await MainActor.run { [weak self] in
                guard let self, self._renderRevision == revision else { return }
                switch result {
                case .success(let (data, pdf)):
                    self.renderedImageData = data
                    self.renderedPdfData = pdf
                case .failure(let error):
                    self.appendWarning(source: "Render", message: error.localizedDescription)
                    self.renderedImageData = nil
                    self.renderedPdfData = nil
                }
            }
        }
    }
}

// MARK: - WorkbenchWorkspaceProviding

extension RSMWorkspaceStore: WorkbenchWorkspaceProviding {

    func runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot) {
        _runAnalysis(hits: selectedHitsSnapshot.selectedHits)
    }

    /// RSM is a single-file workflow: the selection basket is structurally capped to at most
    /// one hit by `WorkbenchFeatureStore`'s single-selection mode, so this guard rejecting
    /// >1 is a defensive check against malformed/legacy state, not a `.first`-style fallback
    /// that would silently mask an invalid multi-hit selection.
    private func _runAnalysis(hits: [WorkflowMeasurementSearchHit]) {
        guard hits.count <= 1 else {
            analysisMessage = "RSM analyzes exactly one file; multiple selected hits are not supported."
            appendWarning(source: "Selection", message: "RSM received \(hits.count) selected hits; expected at most 1.")
            return
        }
        guard let hit = hits.first else {
            analysisMessage = "No files selected."
            return
        }

        let filePath = hit.measurementFilePath
        let title = hit.sampleBatchAndSubstrate
        let view = activeView
        let capturedNumeric = cachedSampleNumericDisplay[hit.sampleKey] ?? [:]
        let displayState = heatmapRenderState(heatmapDisplayState, hit: hit, numeric: capturedNumeric)
        let styleDefaults = globalPlotDefaults
        let capturedWorkflowID = workflowID

        analysisTask?.cancel()
        isAnalyzing = true
        analysisMessage = nil
        saveMessage = nil
        renderedImageData = nil
        renderedPdfData = nil
        _renderRevision &+= 1
        let revision = _renderRevision
        warningLog.clear()

        analysisTask = Task { [weak self] in
            let parsed = await Task.detached(priority: .userInitiated) {
                () -> Result<(CanonicalRSMDataset, Data, Data, RSMView), Error> in
                do {
                    let measurement = try RSMTextLoader().load(fileURL: URL(fileURLWithPath: filePath))
                    let dataset = RSMDataParser.interpret(measurement, title: title, sourceRef: filePath)
                    // Auto-correct view if the data's fixed axis conflicts with the chosen view.
                    let effectiveView = dataset.isViewCompatible(view) ? view : dataset.recommendedView
                    let payload = try Self.buildHeatmapPayload(
                        from: dataset,
                        workflowID: capturedWorkflowID,
                        view: effectiveView,
                        displayState: displayState,
                        title: title
                    )
                    let output = try Self.renderHeatmap(
                        payload: payload,
                        displayState: displayState,
                        globalPlotDefaults: styleDefaults
                    )
                    return .success((dataset, output.imageData, output.pdfData, effectiveView))
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self, !Task.isCancelled, self._renderRevision == revision else { return }

            switch parsed {
            case .success(let (dataset, imageData, pdfData, usedView)):
                self.parsedDataset = dataset
                self.renderedImageData = imageData
                self.renderedPdfData = pdfData
                if usedView != view {
                    self.activeView = usedView
                    self.analysisMessage = "Auto-selected \(usedView.rawValue.uppercased()) view (data is a \(usedView.rawValue.uppercased())-plane scan)."
                } else {
                    self.analysisMessage = "Rendered \(view.rawValue.uppercased()) heatmap."
                }
                self.cachedInputFiles = [filePath]
                self.cachedSampleKeys = [hit.sampleKey]
                self.analyzedHit = hit
                self.analyzedNumericDisplay = capturedNumeric
                self.commitRunTrace()

            case .failure(let error):
                self.parsedDataset = nil
                self.renderedImageData = nil
                self.renderedPdfData = nil
                let msg: String
                if let e = error as? RSMDataParser.ParseError {
                    msg = e.errorDescription ?? e.localizedDescription
                } else if let e = error as? RSMHeatmapPayloadBuilderError {
                    msg = e.errorDescription ?? e.localizedDescription
                } else {
                    msg = error.localizedDescription
                }
                self.appendWarning(source: "RSM", message: msg)
                self.analysisMessage = "RSM render failed."
            }

            self.isAnalyzing = false
        }
    }

    func buildRunTrace() -> WorkbenchRunTraceProjection? {
        guard !cachedInputFiles.isEmpty else { return nil }
        return WorkbenchRunTraceProjection(
            runID: UUID().uuidString,
            workflowID: workflowID,
            inputFiles: cachedInputFiles,
            axisMapping: WorkbenchAxisMapping(xField: activeView.xLabel, yField: activeView.yLabel),
            semanticParams: ["view": activeView.rawValue],
            outputImagePath: "",
            manifestPath: "",
            generatedAt: Date()
        )
    }

    var activeImageData: Data? { renderedImageData }
    var activePdfData: Data? { renderedPdfData }
    var activeLayout: WorkbenchPlotLayout? { nil }
    var seriesLabelOverrides: [String: String] { [:] }
    var relatedCharts: [WorkbenchResultReference]? { nil }
    var libraryRootURL: URL? {
        lastLibraryRootPath.isEmpty ? nil : URL(fileURLWithPath: lastLibraryRootPath)
    }
}

// MARK: - ActiveChartProviding

extension RSMWorkspaceStore: ActiveChartProviding {
    var activeChartPNG: Data? { renderedImageData }
    var activeChartManifestPayload: WorkbenchPlotPayload? { nil }
    var activeChartSampleKeys: [String] { cachedSampleKeys }
    func buildActiveChartMetrics() -> [PendingMetricEntry] { [] }
}

// MARK: - AnalysisPackProviding

extension RSMWorkspaceStore: AnalysisPackProviding, PackRestoreFailureReporting {
    typealias PackConfig = RSMPackConfig
    typealias PackResult = RSMPackResult

    var packWorkflowID: String { workflowID }
    var packInputFiles: [String] { cachedInputFiles }
    var packSampleKeys: [String] { cachedSampleKeys }
    var hasAnalysisResult: Bool { renderedImageData != nil }

    func buildPackConfig() -> RSMPackConfig {
        let searchContext = AnalysisPackSearchContext(
            cachedSearchResults: cachedSearchResults,
            selectionReading: selectionReading,
            workflowID: workflowID
        )
        return RSMPackConfig(
            packState: RSMPackState(
                sourceFileIdentity: cachedInputFiles.first,
                detectorColumnName: parsedDataset?.detectorColumnName ?? "",
                activeView: activeView
            ),
            displayState: heatmapDisplayState,
            cachedSearchResults: searchContext.cachedSearchResults,
            selectedSearchResultIDs: searchContext.selectedSearchResultIDs,
            analyzedHit: analyzedHit,
            analyzedNumericDisplay: analyzedNumericDisplay
        )
    }

    func buildPackResult() -> RSMPackResult { RSMPackResult() }
    func autoPackLabel() -> String {
        analysisPackLabel(
            sampleBatchAndSubstrate: analyzedHit?.sampleBatchAndSubstrate,
            device: nil,
            fallback: "RSM"
        )
    }

    func restoreFromPack(
        config: RSMPackConfig,
        result: RSMPackResult,
        pack: AnalysisPack,
        restoreSearchState: @escaping ([WorkflowMeasurementSearchHit], String) -> Void,
        seedSelection: @escaping (Set<String>, [WorkflowMeasurementSearchHit]) -> Void
    ) {
        packRestoreErrorMessage = nil
        activeView = config.packState.activeView
        heatmapDisplayState = config.displayState
        cachedSearchResults = config.cachedSearchResults
        cachedInputFiles = pack.filePaths
        cachedSampleKeys = pack.sampleKeys
        analyzedHit = config.analyzedHit ?? HeatmapTitleResolution.analyzedHit(
            in: config.cachedSearchResults, file: pack.filePaths.first, sampleKey: pack.sampleKeys.first)
        analyzedNumericDisplay = config.analyzedNumericDisplay

        if lastLibraryRootPath.isEmpty, let vaultRoot = vault?.libraryRootPath, !vaultRoot.isEmpty {
            lastLibraryRootPath = vaultRoot
        }

        seedSelection(Set(config.selectedSearchResultIDs), config.cachedSearchResults)
        restoreSearchState(config.cachedSearchResults, config.searchQueryText)

        guard let sourceIdentity = config.packState.sourceFileIdentity, !sourceIdentity.isEmpty else {
            return
        }

        let packState = config.packState
        let displayState = heatmapRenderState(config.displayState, hit: analyzedHit, numeric: titleNumericDisplay)
        let styleDefaults = globalPlotDefaults
        let title = analyzedHit?.sampleBatchAndSubstrate ?? pack.label
        let capturedWorkflowID = workflowID

        analysisTask?.cancel()
        isAnalyzing = true
        renderedImageData = nil
        renderedPdfData = nil
        _renderRevision &+= 1
        let revision = _renderRevision
        warningLog.clear()

        analysisTask = Task { [weak self] in
            let parsed = await Task.detached(priority: .userInitiated) {
                () -> Result<(CanonicalRSMDataset, Data, Data), Error> in
                do {
                    let measurement = try RSMTextLoader().load(fileURL: URL(fileURLWithPath: sourceIdentity))
                    let dataset = RSMDataParser.interpret(measurement, title: title, sourceRef: sourceIdentity)
                    let payload = try Self.buildHeatmapPayload(
                        from: dataset,
                        workflowID: capturedWorkflowID,
                        view: packState.activeView,
                        displayState: displayState,
                        title: title
                    )
                    let output = try Self.renderHeatmap(
                        payload: payload,
                        displayState: displayState,
                        globalPlotDefaults: styleDefaults
                    )
                    return .success((dataset, output.imageData, output.pdfData))
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self, !Task.isCancelled, self._renderRevision == revision else { return }

            switch parsed {
            case .success(let (dataset, imageData, pdfData)):
                self.parsedDataset = dataset
                self.renderedImageData = imageData
                self.renderedPdfData = pdfData
                self.isAnalyzing = false
                self.commitRunTrace()
            case .failure(let error):
                self.parsedDataset = nil
                self.renderedImageData = nil
                self.renderedPdfData = nil
                self.appendWarning(source: "RSM Restore", message: error.localizedDescription)
                // loadPack()'s synchronous PackRestoreFailureReporting check already ran and
                // wrote the optimistic "Loaded" message before this async reparse finished, so
                // correct it here the same way loadPack() would have for a synchronous failure.
                self.packRestoreErrorMessage = error.localizedDescription
                self.activePackID = nil
                self.analysisMessage = error.localizedDescription
                self.isAnalyzing = false
            }
        }
    }

    /// Maps a raw detector column name to a publication-standard default label.
    /// "Detector" (case-insensitive) and empty strings map to "Intensity (counts)";
    /// all other names are preserved as-is.
    nonisolated static func publicationZLabel(for detectorColumnName: String) -> String {
        let lower = detectorColumnName.lowercased()
        if lower == "detector" || lower.isEmpty {
            return WorkbenchPlotDisplayVocabulary.plotLabel(for: .diffractionIntensity)
        }
        return detectorColumnName
    }

    nonisolated private static func buildHeatmapPayload(
        from dataset: CanonicalRSMDataset,
        workflowID: String,
        view: RSMView,
        displayState: HeatmapTabRenderState,
        title: String
    ) throws -> HeatmapPlotPayload {
        let baseZLabel = displayState.zLabelOverride.isEmpty
            ? Self.publicationZLabel(for: dataset.detectorColumnName)
            : displayState.zLabelOverride
        var payload = try RSMHeatmapPayloadBuilder.build(
            from: dataset,
            options: .init(
                workflowID: workflowID,
                view: view,
                title: displayState.titleOverride.isEmpty ? title : displayState.titleOverride,
                zLabel: baseZLabel
            )
        )

        if !displayState.xLabelOverride.isEmpty { payload.xLabel = displayState.xLabelOverride }
        if !displayState.yLabelOverride.isEmpty { payload.yLabel = displayState.yLabelOverride }
        // Precedence: displayState override > payload.colormapKey (RSM builder default) >
        // workflow default > viridis fallback (applied later in HeatmapRenderer).
        // A nil displayState.colormapKey means "no explicit override" — must not clobber
        // the RSM builder's rsmTurbo default with viridis.
        if let colormapOverride = displayState.colormapKey { payload.colormapKey = colormapOverride }

        return payload
    }

    nonisolated private static func renderHeatmap(
        payload: HeatmapPlotPayload,
        displayState: HeatmapTabRenderState,
        globalPlotDefaults: [String: String]
    ) throws -> HeatmapRenderPipeline.Output {
        return try HeatmapRenderPipeline.render(.init(
            payload: payload,
            colorScaleMode: displayState.colorScaleMode,
            zDomainState: displayState.zDomainState,
            chartStyle: WorkbenchChartStyle.from(styleParams: globalPlotDefaults),
            showColorbar: displayState.showColorbar,
            showTitle: displayState.showTitle,
            xTickCount: displayState.xTickCount,
            yTickCount: displayState.yTickCount,
            interpolationMode: displayState.interpolationMode
        ))
    }
}
