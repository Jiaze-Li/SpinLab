import SwiftUI
import SpinLabDomain

@MainActor
protocol ActiveChartProviding: AnyObject {
    /// Manifest payload for the active chart. sourceRef must be populated on all series.
    var activeChartManifestPayload: WorkbenchPlotPayload? { get }
}

// MARK: - WorkbenchWorkspaceProviding

/// Unified capability contract for all workflow workspace stores.
///
/// Inherits canvas interaction (`WorkbenchPlottingStore`), pack save/load (`AnalysisPackProviding`),
/// chart data (`ActiveChartProviding`), and the Library root (`WorkbenchLibraryLinked`).
/// `WorkflowWorkspaceLeftColumn`/`WorkflowWorkspaceRightColumn` render shared UI
/// against this protocol; workflow-specific content goes into ViewBuilder slots.
@MainActor
protocol WorkbenchWorkspaceProviding: WorkbenchPlottingStore, AnalysisPackProviding, ActiveChartProviding, WorkbenchLibraryLinked {

    // MARK: Execution

    /// Sole Analyze entry point. Callers must build an immutable `WorkbenchSelectedHitsSnapshot`
    /// once (see `WorkbenchFeatureStore.selectedHitsSnapshot(for:)`) before invoking this — the
    /// non-optional parameter is intentional: it structurally rules out a live-state fallback
    /// inside conforming implementations. Once a run starts, it must not re-read live search
    /// results, `cachedSearchResults`, or live selection IDs for that run.
    func runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot)
    var isAnalyzing: Bool { get }

    // MARK: Re-render (style / label change without full re-analysis)

    func rerenderForStyleChange()

    // MARK: Clear

    /// Clears the workflow's local search caches. 3ω also clears its secondary RT search.
    func clearResults()
    /// Clears only chart / tab render state (images, trace, layout).
    func clearPlot()

    // MARK: Warning

    var warningLog: WorkbenchWarningLog { get set }

    // MARK: Trace (workspace level, not part of the Plot System)

    /// Trace of the most recent run; nil = not run yet.
    var currentRunTrace: WorkbenchRunTraceProjection? { get set }

    /// Build a trace snapshot from the current analysis state.
    /// Called by `commitRunTrace()` after analysis completes.
    func buildRunTrace() -> WorkbenchRunTraceProjection?

    /// Rows of the workflow's own in the trace panel; none by default.
    var runTraceDetails: [WorkbenchRunTraceDetail] { get }

    // MARK: Display cache

    var cachedSampleNumericDisplay: [String: [String: String]] { get set }
    var cachedSearchResults: [WorkflowMeasurementSearchHit] { get set }

    // MARK: Chart access (derived from tabs)

    var activeImageData: Data? { get }
    var activePdfData: Data? { get }
    var activeLayout: WorkbenchPlotLayout? { get }
    var activeLegendDragGeometry: PlotLegendDragGeometry? { get }
    var activeAxisHitGeometry: PlotAxisHitGeometry? { get }
    var seriesLabelOverrides: [String: String] { get }

    // MARK: Series reordering (opt-in)

    /// Commits a new bottom-to-top series order from the canvas.
    func updateSeriesOrder(_ order: [String])

    /// Preferred by the shell over `analysisMessage` when non-nil.
    var saveMessage: String? { get }
}

// MARK: - Default implementations

extension WorkbenchWorkspaceProviding {
    func clearResults() {
        cachedSearchResults = []
        cachedSampleNumericDisplay = [:]
    }

    func cachedSearchPackLabel(device: String?) -> String {
        analysisPackLabel(
            sampleBatchAndSubstrate: cachedSearchResults.first?.sampleBatchAndSubstrate,
            device: device,
            fallback: "Unknown"
        )
    }

    /// Render-path-agnostic export envelope composed from `activeImageData`/`activePdfData`.
    /// `WorkbenchPlotCanvas` consumes this without knowing which render path produced it.
    var activeExportArtifacts: WorkbenchGraphicExportArtifacts {
        WorkbenchGraphicExportArtifacts(pngData: activeImageData, pdfData: activePdfData)
    }

    /// Append a warning to the log. Unified entry point for all workflows.
    /// Same source+message pairs are coalesced inside `WorkbenchWarningLog`,
    /// so reruns of analyze/load/scaling don't stack identical entries.
    func appendWarning(source: String, message: String) {
        warningLog.append(source: source, message: message)
    }

    /// Generate and commit the run trace from current state.
    /// Call this at the end of `runAnalysis()` after results are applied.
    func commitRunTrace() {
        currentRunTrace = buildRunTrace()
    }

    var runTraceDetails: [WorkbenchRunTraceDetail] { [] }

    func updateSeriesOrder(_ order: [String]) {}

    var activeLegendDragGeometry: PlotLegendDragGeometry? { activeLayout?.legendDragGeometry }
    var activeAxisHitGeometry: PlotAxisHitGeometry? { activeLayout?.axisHitGeometry }

    var saveMessage: String? { nil }
}

@MainActor
protocol IngestionResultBackedWorkspace: WorkbenchWorkspaceProviding {
    associatedtype IngestionResult: DeviceScopedIngestionResult
    var ingestionResult: IngestionResult? { get set }
}

extension IngestionResultBackedWorkspace {
    var hasAnalysisResult: Bool { ingestionResult != nil }

    func autoPackLabel() -> String {
        cachedSearchPackLabel(device: ingestionResult?.device)
    }
}

@MainActor
protocol StandardIngestionPlotClearing: IngestionResultBackedWorkspace, AnalysisTaskCancelling, WorkbenchTabRenderedPlotStore {
    var saveMessage: String? { get set }
    var _titleTokens: [String: String] { get set }
    var cachedSampleKeys: [String] { get set }
    var cachedInputFiles: [String] { get set }
}

extension StandardIngestionPlotClearing {
    func clearPlot() {
        cancelInflightWork()
        ingestionResult = nil
        currentRunTrace = nil
        analysisMessage = nil
        saveMessage = nil
        _titleTokens = [:]
        warningLog.clear()
        activePackID = nil
        cachedSampleKeys = []
        cachedInputFiles = []
        tabs.clearAll()
    }
}

// MARK: - WorkbenchWarningEntry

/// Universal warning entry for all workflow analysis pipelines.
struct WorkbenchWarningEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let source: String
    let message: String

    init(source: String, message: String) {
        self.timestamp = Date()
        self.source = source
        self.message = message
    }
}

// MARK: - WorkbenchWarningLog

/// Shell-level container for workflow warnings. Enforces a single rule for
/// every workflow: identical source+message pairs are coalesced, so reruns
/// of analyze / load / scaling never stack duplicates. Stores can only
/// mutate the log through `append(...)` and `clear()` — direct array
/// manipulation is impossible by construction.
struct WorkbenchWarningLog: Sendable {
    private(set) var entries: [WorkbenchWarningEntry] = []

    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }

    mutating func append(source: String, message: String) {
        guard !entries.contains(where: { $0.source == source && $0.message == message }) else { return }
        entries.append(WorkbenchWarningEntry(source: source, message: message))
    }

    mutating func clear() {
        entries.removeAll()
    }
}
