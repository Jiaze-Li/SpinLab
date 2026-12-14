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

/// What one selected RSM file yields.
struct RSMFigureInput: Sendable {
    let measurement: LoadedMeasurement
    let warnings: [String]
}

// MARK: - RSMWorkspaceStore

/// Workspace store for the RSM (Reciprocal Space Map) workflow.
///
/// Loads the selected scan and hands it to `RSMPlotComputation`, which interprets it and draws the
/// heatmap; this store keeps only the page's display state and the result for WorkbenchPlotCanvas.
/// One figure per selected file; the shared pager shows one at a time.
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

    var activeView: RSMView = .hl {
        didSet { if !isAdaptingView { chosenView = activeView } }
    }
    /// The view the user picked (or a Pack restored). A scan whose fixed axis does not allow it is drawn in the
    /// recommended view with a warning, and the choice stays for the next scan.
    @ObservationIgnored private(set) var chosenView: RSMView = .hl
    @ObservationIgnored private var isAdaptingView = false

    // MARK: - Render output

    private(set) var renderedImageData: Data?
    /// Vector PDF artifact rendered from the same payload/layout as `renderedImageData`.
    private(set) var renderedPdfData: Data?
    /// Layout from the most recent RSM render; powers axis double-click hit-testing.
    private(set) var renderedLayout: HeatmapPlotLayout?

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

    private(set) var figureSet = WorkbenchFigureSet<RSMFigureInput>()
    @ObservationIgnored private var rerenderAfterAnalysis = false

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
        // A change made while a file is being read or drawn is applied once it is done.
        guard !isAnalyzing else {
            rerenderAfterAnalysis = true
            return
        }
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
        rerenderAfterAnalysis = false
        figureSet = .init()
        parsedDataset = nil
        renderedImageData = nil
        renderedPdfData = nil
        renderedLayout = nil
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
            ? RSMPlotComputation.publicationZLabel(for: parsedDataset?.detectorColumnName ?? "")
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
            semanticParams: warningLog.recorded(in: ["view": view.rawValue])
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
        let display = computationDisplay(
            heatmapRenderState(heatmapDisplayState, hit: analyzedHit, numeric: titleNumericDisplay)
        )
        _renderRevision &+= 1
        let revision = _renderRevision

        Task.detached(priority: .userInitiated) {
            let result: Result<(Data, Data, HeatmapPlotLayout), Error>
            do {
                let output = try RSMPlotComputation.render(
                    dataset: dataset, view: view, title: dataset.title, display: display
                )
                result = .success((output.imageData, output.pdfData, output.layout))
            } catch {
                result = .failure(error)
            }

            await MainActor.run { [weak self] in
                guard let self, self._renderRevision == revision else { return }
                switch result {
                case .success(let (data, pdf, layout)):
                    self.renderedImageData = data
                    self.renderedPdfData = pdf
                    self.renderedLayout = layout
                case .failure(let error):
                    self.appendWarning(source: "Render", message: error.localizedDescription)
                    self.renderedImageData = nil
                    self.renderedPdfData = nil
                    self.renderedLayout = nil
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

    /// Reads every selected file, then draws the first one; the pager draws the others on demand.
    private func _runAnalysis(hits: [WorkflowMeasurementSearchHit]) {
        guard !hits.isEmpty else {
            analysisMessage = "No files selected."
            return
        }
        let numeric = hits.map { cachedSampleNumericDisplay[$0.sampleKey] ?? [:] }
        let rootPath = lastLibraryRootPath
        figureSet = .init()
        let revision = beginRender()

        analysisTask = Task { [weak self] in
            var pages = await Task.detached(priority: .userInitiated) {
                zip(hits, numeric).map { hit, numericDisplay in
                    WorkbenchFigureSet<RSMFigureInput>.Page(
                        hit: hit, numericDisplay: numericDisplay,
                        content: Result {
                            let (measurement, warnings) = try Self.loadMeasurement(
                                inputRef: hit.inputRef, filePath: hit.measurementFilePath, libraryRootPath: rootPath
                            )
                            return RSMFigureInput(measurement: measurement, warnings: warnings)
                        }
                    )
                }
            }.value
            guard let self, !Task.isCancelled, self._renderRevision == revision else { return }
            pages[0].titleOverride = self.heatmapDisplayState.titleOverride
            self.figureSet = WorkbenchFigureSet(pages: pages)
            self.showCurrentPage()
        }
    }

    /// Takes the figure off the screen (so nothing stale can be saved) and starts a new render revision.
    private func beginRender() -> UInt64 {
        analysisTask?.cancel()
        rerenderAfterAnalysis = false
        isAnalyzing = true
        analysisMessage = nil
        saveMessage = nil
        currentRunTrace = nil
        renderedImageData = nil
        renderedPdfData = nil
        renderedLayout = nil
        warningLog.clear()
        _renderRevision &+= 1
        return _renderRevision
    }

    /// Draws the current page's file with the parameters the Workbench has now.
    private func showCurrentPage() {
        guard let page = figureSet.current else { return }
        let hit = page.hit
        let revision = beginRender()
        let inputIdentity = hit.inputRef?.stableID ?? hit.measurementFilePath
        let title = hit.sampleBatchAndSubstrate
        let view = chosenView
        let display = computationDisplay(heatmapRenderState(heatmapDisplayState, hit: hit, numeric: page.numericDisplay))

        analysisTask = Task { [weak self] in
            let parsed = await Task.detached(priority: .userInitiated) {
                () -> Result<(RSMPlotComputation.Candidate, [String]), Error> in
                Result {
                    let input = try page.content.get()
                    // A view that the scan's fixed axis does not allow is replaced by the recommended one.
                    let candidate = try RSMPlotComputation.run(
                        measurement: input.measurement, title: title, sourceRef: inputIdentity,
                        requestedView: view, adaptView: true, display: display
                    )
                    return (candidate, input.warnings)
                }
            }.value

            guard let self, !Task.isCancelled, self._renderRevision == revision else { return }
            if self.rerenderAfterAnalysis {
                self.showCurrentPage()
                return
            }

            switch parsed {
            case .success(let (candidate, warnings)):
                let usedView = candidate.view
                self.parsedDataset = candidate.dataset
                self.renderedImageData = candidate.imageData
                self.renderedPdfData = candidate.pdfData
                self.renderedLayout = candidate.layout
                for warning in warnings {
                    self.appendWarning(source: "RSM", message: warning)
                }
                self.isAdaptingView = true
                self.activeView = usedView
                self.isAdaptingView = false
                if usedView != view {
                    self.appendWarning(source: "RSM", message: "The \(view.rawValue.uppercased()) view needs a scan with the matching fixed axis; this scan is drawn in the \(usedView.rawValue.uppercased()) view. Your \(view.rawValue.uppercased()) choice stays for the next scan.")
                    self.analysisMessage = "Auto-selected \(usedView.rawValue.uppercased()) view (data is a \(usedView.rawValue.uppercased())-plane scan)."
                } else {
                    self.analysisMessage = "Rendered \(view.rawValue.uppercased()) heatmap."
                }
                self.cachedInputFiles = [inputIdentity]
                self.cachedSampleKeys = [hit.sampleKey]
                self.analyzedHit = hit
                self.analyzedNumericDisplay = page.numericDisplay
                self.commitRunTrace()

            case .failure(let error):
                self.parsedDataset = nil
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
            semanticParams: warningLog.recorded(in: ["view": activeView.rawValue]),
            outputImagePath: "",
            manifestPath: "",
            generatedAt: Date()
        )
    }

    var activeImageData: Data? { renderedImageData }
    var activePdfData: Data? { renderedPdfData }
    var activeLayout: WorkbenchPlotLayout? { nil }
    var activeAxisHitGeometry: PlotAxisHitGeometry? { renderedLayout?.axisHitGeometry }
    var seriesLabelOverrides: [String: String] { [:] }
    var relatedCharts: [WorkbenchResultReference]? { nil }
    var libraryRootURL: URL? {
        lastLibraryRootPath.isEmpty ? nil : URL(fileURLWithPath: lastLibraryRootPath)
    }
}

// MARK: - WorkbenchFigurePaging

extension RSMWorkspaceStore: WorkbenchFigurePaging {
    var figurePageCount: Int { figureSet.pages.count }
    var figurePageIndex: Int { figureSet.index }
    var figurePageLabel: String { figureSet.currentLabel }
    var canChangeFigurePage: Bool { !isAnalyzing }

    func showFigurePage(_ index: Int) {
        guard canChangeFigurePage, figureSet.move(to: index, titleOverride: &heatmapDisplayState.titleOverride) else { return }
        showCurrentPage()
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
        figureSet = .init()
        rerenderAfterAnalysis = false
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

        let inputRef = analyzedHit?.inputRef
        let rootPath = lastLibraryRootPath
        let packState = config.packState
        let display = computationDisplay(
            heatmapRenderState(config.displayState, hit: analyzedHit, numeric: titleNumericDisplay)
        )
        let title = analyzedHit?.sampleBatchAndSubstrate ?? pack.label

        analysisTask?.cancel()
        isAnalyzing = true
        renderedImageData = nil
        renderedPdfData = nil
        renderedLayout = nil
        _renderRevision &+= 1
        let revision = _renderRevision
        warningLog.clear()

        analysisTask = Task { [weak self] in
            let parsed = await Task.detached(priority: .userInitiated) {
                () -> Result<(CanonicalRSMDataset, Data, Data, HeatmapPlotLayout, [String]), Error> in
                do {
                    let (measurement, warnings) = try Self.loadMeasurement(
                        inputRef: inputRef, filePath: sourceIdentity, libraryRootPath: rootPath
                    )
                    let candidate = try RSMPlotComputation.run(
                        measurement: measurement, title: title, sourceRef: sourceIdentity,
                        requestedView: packState.activeView, adaptView: false, display: display
                    )
                    return .success((candidate.dataset, candidate.imageData, candidate.pdfData, candidate.layout, warnings))
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self, !Task.isCancelled, self._renderRevision == revision else { return }

            switch parsed {
            case .success(let (dataset, imageData, pdfData, layout, warnings)):
                self.parsedDataset = dataset
                self.renderedImageData = imageData
                self.renderedPdfData = pdfData
                self.renderedLayout = layout
                for warning in warnings {
                    self.appendWarning(source: "RSM Restore", message: warning)
                }
                self.isAnalyzing = false
                if self.rerenderAfterAnalysis { self.rerenderForStyleChange() }
                self.commitRunTrace()
            case .failure(let error):
                self.parsedDataset = nil
                self.renderedImageData = nil
                self.renderedPdfData = nil
                self.renderedLayout = nil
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

    /// Reads an RSM measurement from either a standard (V2) Dataset via `resolveMeasurementInput`
    /// or a legacy file path via `RSMTextLoader`.
    nonisolated static func loadMeasurement(
        inputRef: WorkbenchInputRef?,
        filePath: String,
        libraryRootPath: String
    ) throws -> (LoadedMeasurement, [String]) {
        guard let ref = inputRef else {
            return (try RSMTextLoader().load(fileURL: URL(fileURLWithPath: filePath)), [])
        }
        guard case let .datasetV2(datasetID, _, sampleUID, _, _) = ref, !libraryRootPath.isEmpty else {
            throw LibraryAssetError.v2Required
        }
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let resolved = try service.resolveMeasurementInput(
            datasetID: datasetID,
            expectedSampleUID: sampleUID,
            rootURL: URL(fileURLWithPath: libraryRootPath, isDirectory: true)
        )
        if resolved.isSampleTrashed {
            throw LibraryAssetError.ownershipViolation("the owning sample of '\(datasetID)' is in the Trash")
        }
        guard resolved.workflowID?.lowercased() == WorkflowKey.rsm.rawValue else {
            throw LibraryAssetError.invalidPayload("this file is not confirmed as an RSM measurement")
        }
        var warnings: [String] = []
        switch resolved.sourceAvailability {
        case .available: break
        case .missing:
            warnings.append("The original source file payload is missing; the standard dataset is still readable.")
        case let .corrupt(reason):
            warnings.append("The original source file payload is damaged (\(reason)); the standard dataset is still readable.")
        }
        return (try resolved.loaded, warnings)
    }

    /// The computation's display input: the page's display state (title already resolved) and styling.
    private func computationDisplay(_ displayState: HeatmapTabRenderState) -> RSMPlotComputation.DisplayInput {
        RSMPlotComputation.DisplayInput(
            displayState: displayState, globalPlotDefaults: globalPlotDefaults, workflowID: workflowID
        )
    }
}
