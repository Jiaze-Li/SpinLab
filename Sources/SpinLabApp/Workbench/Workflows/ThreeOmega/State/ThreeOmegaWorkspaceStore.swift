import CryptoKit
import Foundation
import Observation
import SpinLabDomain

enum ThreeOmegaTransportRequirement: String, CaseIterable, Hashable, Sendable {
    case rt = "RT"
    case lxx = "Lxx"
    case lxy = "Lxy"
    case d = "d"
}

enum ThreeOmegaTransportDerivedStatus: Hashable, Sendable {
    case idle
    case refreshing
    case missing([ThreeOmegaTransportRequirement])
    case ready
    case unavailable(String)
}

/// Isolated state and actions for the 3ω AHE workflow workspace.
///
/// Owned by `WorkbenchFeatureStore`. Views bind directly to this store.
/// Geometry parameters are session-only (not persisted).
struct ThreeOmegaSaveQuestion: Identifiable {
    let id = UUID()
    struct Choice: Identifiable {
        let id = UUID()
        let title: String
        var isDestructive = false
        let action: @MainActor () -> Void
    }

    let title: String
    let message: String
    let choices: [Choice]
}

struct ThreeOmegaTargetOption: Hashable, Sendable {
    let key: String
    let title: String
}

@MainActor
@Observable
final class ThreeOmegaWorkspaceStore {

    let workflowID: String
    let relatedRTWorkflowID: String?
    @ObservationIgnored let env: WorkbenchEnvironment

    // MARK: - Search / Selection bridge

    var cachedSearchResults: [WorkflowMeasurementSearchHit] = []
    /// Injected by WorkbenchFeatureStore; typed protocol reference to WorkbenchSelectionRuntime.
    @ObservationIgnored weak var selectionReading: (any SelectionReading)?

    // MARK: - RT file search (independent of main 3w search)

    static let rtQueryDefaultsKey = "workbench.searchQuery.3w.rt"

    /// Injected by WorkbenchFeatureStore. When set, the five RT session properties
    /// below forward reads/writes through it. When nil (standalone/test construction),
    /// they fall back to the backing _rt* vars so existing behaviour is unchanged.
    @ObservationIgnored weak var secondaryInputRuntime: WorkbenchSecondaryInputSearchRuntime?

    // Standalone/unwired fallback only. Wired app path reads from the secondary runtime via the
    // property below. Only used when secondaryInputRuntime is nil (e.g. direct ThreeOmegaWorkspaceStore
    // construction in tests that do not go through WorkbenchFeatureStore).
    @ObservationIgnored private var _rtQuery: String = ""
    var rtQuery: String {
        get { secondaryInputRuntime?.query(forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) ?? _rtQuery }
        set {
            if let rt = secondaryInputRuntime { rt.setQuery(newValue, forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) }
            else { _rtQuery = newValue }
        }
    }

    @ObservationIgnored private var _rtSearchResults: [WorkflowMeasurementSearchHit] = []
    var rtSearchResults: [WorkflowMeasurementSearchHit] {
        get { secondaryInputRuntime?.results(forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) ?? _rtSearchResults }
        set {
            if let rt = secondaryInputRuntime { rt.setResults(newValue, forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) }
            else { _rtSearchResults = newValue }
        }
    }

    @ObservationIgnored private var _rtSearchMessage: String? = nil
    var rtSearchMessage: String? {
        get { secondaryInputRuntime?.message(forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) ?? _rtSearchMessage }
        set {
            if let rt = secondaryInputRuntime { rt.setMessage(newValue, forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) }
            else { _rtSearchMessage = newValue }
        }
    }

    @ObservationIgnored private var _isRTSearching: Bool = false
    var isRTSearching: Bool {
        get { secondaryInputRuntime?.isSearching(forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) ?? _isRTSearching }
        set {
            if let rt = secondaryInputRuntime { rt.setIsSearching(newValue, forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) }
            else { _isRTSearching = newValue }
        }
    }

    @ObservationIgnored private var _showRTPopover: Bool = false
    var showRTPopover: Bool {
        get { secondaryInputRuntime?.isPopoverVisible(forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) ?? _showRTPopover }
        set {
            if let rt = secondaryInputRuntime { rt.setPopoverVisible(newValue, forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) }
            else { _showRTPopover = newValue }
        }
    }

    @ObservationIgnored private var _selectedRTHit: WorkflowMeasurementSearchHit? = nil
    var selectedRTHit: WorkflowMeasurementSearchHit? {
        get { secondaryInputRuntime?.selectedHit(forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) ?? _selectedRTHit }
        set {
            if let rt = secondaryInputRuntime { rt.setSelectedHit(newValue, forSlot: WorkbenchSecondaryInputSearchRuntime.rtSlotID) }
            else { _selectedRTHit = newValue }
        }
    }

    /// Set during restore; consumed on first 3w search to rebuild selectedRTHit.
    var pendingRTSidecarPath: String?

    // MARK: - RT analysis state (set by selectRTHit, cleared by clearRTSelection)

    var cachedRTResult: RTAnalysisResult?
    let standardRun = ThreeOmegaStandardRun()
    var isAnalyzingRT: Bool = false
    var rtAnalysisMessage: String?

    init(workflowID: String, relatedRTWorkflowID: String? = nil, env: WorkbenchEnvironment = .live) {
        self.workflowID = workflowID
        self.relatedRTWorkflowID = relatedRTWorkflowID
        self.env = env
        self._rtQuery = UserDefaults.standard.string(forKey: Self.rtQueryDefaultsKey) ?? ""
    }

    // MARK: - Geometry (session-only, not persisted)

    var geometry = ThreeOmegaGeometry()
    var v3Method: ThreeOmegaV3Method = .highField

    // MARK: - Per-tab RAHE method (independent of v3Method used by Scaling Law)

    var rahe1omegaMethod: ThreeOmegaV3Method = .highField
    var rahe3omegaMethod: ThreeOmegaV3Method = .highField
    var rahe1omegaVsDeviceMethod: ThreeOmegaV3Method = .highField
    var rahe3omegaVsDeviceMethod: ThreeOmegaV3Method = .highField

    /// The RAHE method for the currently active device-angle tab (nil otherwise).
    var activeRAHEMethod: ThreeOmegaV3Method? {
        switch tabs.activeTab {
        case .rahe1omegaVsDevice: return rahe1omegaVsDeviceMethod
        case .rahe3omegaVsDevice: return rahe3omegaVsDeviceMethod
        default: return nil
        }
    }

    // MARK: - Result target (where α/β are recorded; chosen by the user, never inferred)

    /// Library sample key; empty = not chosen, so Save keeps the chart only.
    var scalingTargetSampleKey: String = ""
    var scalingTargetDevice: String = ""
    var scalingTargetOptions: [ThreeOmegaTargetOption] = []
    /// Inputs of the latest analysis: a target does not carry over to different files.
    @ObservationIgnored var _targetInputFiles: Set<String> = []

    /// Set when Save needs an answer (which fit range, or replacing α/β); nothing is written until then.
    var pendingSaveQuestion: ThreeOmegaSaveQuestion?

    /// A convenience guess the user can change: the sample and device most analyzed sweeps came from.
    /// A tie guesses nothing.
    func prefillScalingTarget() {
        guard !_targetWasChosen, scalingTargetSampleKey.isEmpty, let sweeps = ingestionResult?.fieldSweeps else { return }
        func majority(_ values: [String]) -> String {
            let counts = Dictionary(values.filter { !$0.isEmpty }.map { ($0, 1) }, uniquingKeysWith: +)
            guard let top = counts.values.max() else { return "" }
            let leaders = counts.filter { $0.value == top }
            return leaders.count == 1 ? leaders.keys.first ?? "" : ""
        }
        scalingTargetSampleKey = majority(sweeps.compactMap(Self.owningSampleKey))
        if !scalingTargetSampleKey.isEmpty, scalingTargetDevice.isEmpty {
            scalingTargetDevice = majority(sweeps.map(\.device))
        }
    }

    /// True once the user has set either field, "Not set" included; the guess then stays out.
    @ObservationIgnored var _targetWasChosen = false

    func chooseScalingTargetSample(_ key: String) {
        guard key != scalingTargetSampleKey else { return }
        scalingTargetSampleKey = key
        _targetWasChosen = true
    }

    func chooseScalingTargetDevice(_ device: String) {
        guard device != scalingTargetDevice else { return }
        scalingTargetDevice = device
        _targetWasChosen = true
    }

    func clearScalingTarget() {
        scalingTargetSampleKey = ""
        scalingTargetDevice = ""
        _targetWasChosen = false
    }

    func refreshScalingTargetOptions() {
        guard !lastLibraryRootPath.isEmpty else { return }
        let rootURL = URL(fileURLWithPath: lastLibraryRootPath, isDirectory: true)
        scalingTargetOptions = (env.libraryAccess.loadIndex(from: rootURL)?.samples ?? [])
            .map { sample in
                // Disk-side key, as search hits carry it.
                let key = sample.id.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
                return ThreeOmegaTargetOption(key: key, title: sample.displayName)
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    // MARK: - Fit ranges (session-only, not persisted)

    var fitRanges: [ThreeOmegaFitRange] = [ThreeOmegaFitRange()]

    // MARK: - Analysis output

    var ingestionResult: ThreeOmegaIngestionResult?
    var scalingResult: ThreeOmegaScalingResult?
    var transportDerivedStatus: ThreeOmegaTransportDerivedStatus = .idle
    var isRefreshingTransportDerivedPlots: Bool = false
    var currentRunTrace: WorkbenchRunTraceProjection?
    var isAnalyzing: Bool = false
    var analysisMessage: String?
    @ObservationIgnored var packRestoreErrorMessage: String? = nil

    var transportDerivedStatusMessage: String? {
        switch transportDerivedStatus {
        case .idle:
            return nil
        case .refreshing:
            return "Updating Scaling Law…"
        case .missing(let requirements):
            return "Scaling Law unavailable: missing \(requirements.map(\.rawValue).joined(separator: ", "))."
        case .ready:
            return nil
        case .unavailable(let message):
            return message
        }
    }

    /// Save-to-library status message. Written only by `persistToLibrary()`.
    /// Cleared on `clearPlot()` and at analysis start.
    /// Preferred over `analysisMessage` (analysis status) for save status display.
    var saveMessage: String?

    // MARK: - Warning log (persists across runs within the session)

    var warningLog: WorkbenchWarningLog = WorkbenchWarningLog()

    // MARK: - Multi-tab render state (shell capability)

    var tabs = TabRenderManager<ThreeOmegaWorkbenchTab>(defaultTab: .fieldSweep1omega)
    var globalPlotDefaults: [String: String] = [:]

    // MARK: - DualAxis display state

    /// Display-only state for the Temperature Dependence dual-axis tab.
    /// This is intentionally separate from Cartesian XY `TabRenderState`.
    var temperatureDependenceDisplayState = DualAxisDisplayState()

    // MARK: - Plot controls (workflow-specific)

    var titleTemplate: String = "#tab #method #device #sample #氧压 #能量"
    var minGapFraction: Double = 0.15            // Gap: net gap × max peak-to-peak; 0 = not stacked
    var displayUnits: [WorkbenchPhysicalQuantity: String] = [:]

    /// Cached per-sample numericDisplay from library index, populated by WorkbenchFeatureStore after search.
    var cachedSampleNumericDisplay: [String: [String: String]] = [:]
    /// Title tokens resolved from selected hit (sample + numericDisplay). Tab/device added by renderer.
    var _titleTokens: [String: String] = [:]
    var titleDataTokens: [String: String] { _titleTokens }

    // MARK: - Persistence

    /// Set by WorkbenchFeatureStore during search; required for artifact I/O.
    var lastLibraryRootPath: String = ""
    private(set) var persistenceOutcome: PersistenceOutcome?

    func applyPersistenceOutcome(_ outcome: PersistenceOutcome) {
        persistenceOutcome = outcome
    }

    var activeChartPNG: Data? { tabs.activeImageData }

    var activeChartManifestPayload: WorkbenchPlotPayload? { tabs.activeManifestPayload }

    var activeChartSampleKeys: [String] {
        let refs = Set(activeChartManifestPayload?.series.compactMap(\.sourceRef) ?? [])
        let owners = Set((ingestionResult?.fieldSweeps ?? [])
            .filter { $0.sourceFilePath.map(refs.contains) == true }
            .compactMap(Self.owningSampleKey))
        let contributing = cachedSampleKeys.filter(owners.contains)
        return contributing.isEmpty ? cachedSampleKeys : contributing
    }

    // MARK: - Display units

    private static let displayUnitQuantityByKey: [String: WorkbenchPhysicalQuantity] = [
        "sigmaXX": .sigmaXX,
        "scalingLawX": .scalingLawX,
        "scalingLawY": .scalingLawY,
        "temperatureDependenceERatio": .temperatureDependenceERatio,
    ]
    private static let displayUnitKeyByQuantity: [WorkbenchPhysicalQuantity: String] = Dictionary(
        uniqueKeysWithValues: displayUnitQuantityByKey.map { ($1, $0) }
    )

    func displayUnit(for quantity: WorkbenchPhysicalQuantity) -> String {
        displayUnits[quantity] ?? WorkbenchPlotDisplayVocabulary.defaultDisplayUnit(for: quantity) ?? ""
    }

    func persistedDisplayUnits() -> [String: String] {
        Dictionary(uniqueKeysWithValues: displayUnits.compactMap { quantity, unit in
            Self.displayUnitKeyByQuantity[quantity].map { ($0, unit) }
        })
    }

    func restoreDisplayUnits(_ raw: [String: String]) {
        var restored: [WorkbenchPhysicalQuantity: String] = [:]
        for (key, unit) in raw {
            guard let quantity = Self.displayUnitQuantityByKey[key],
                  let spec = WorkbenchPlotDisplayVocabulary.unitSpec(for: quantity),
                  case .success(let valid) = spec.validate(unit),
                  valid != spec.defaultDisplayUnit else { continue }
            restored[quantity] = valid
        }
        displayUnits = restored
    }

    /// Validates `candidate` via `UnitBook` for `quantity`.
    /// Returns `nil` when accepted (re-rendering the affected tab), or a user-facing reason when refused.
    func updateDisplayUnit(_ candidate: String, for quantity: WorkbenchPhysicalQuantity) -> String? {
        guard let spec = WorkbenchPlotDisplayVocabulary.unitSpec(for: quantity) else { return nil }
        switch spec.validate(candidate) {
        case .failure(let error):
            return error.message
        case .success(let valid):
            let current = displayUnit(for: quantity)
            guard valid != current else { return nil }
            if valid == spec.defaultDisplayUnit {
                displayUnits.removeValue(forKey: quantity)
            } else {
                displayUnits[quantity] = valid
            }
            switch quantity {
            case .scalingLawX, .scalingLawY:
                _rerender(tab: .scaling)
            case .sigmaXX, .temperatureDependenceERatio:
                rerenderTemperatureDependenceForDualAxisControlChange()
            default:
                break
            }
            _refreshManifestPayloads()
            return nil
        }
    }

    // cachedManifestPayloads now managed by tabs (TabRenderManager)
    /// Sample keys snapshot from the analysis run that produced current plots.
    @ObservationIgnored var cachedSampleKeys: [String] = []
    /// Per-sample conditions snapshot from the analysis run.
    @ObservationIgnored var cachedConditionsBySampleKey: [String: [String: String]] = [:]
    /// Input file paths snapshot from the analysis run.
    @ObservationIgnored var cachedInputFiles: [String] = []
    /// RT file path snapshot from the analysis run.
    @ObservationIgnored var cachedRTFilePath: String? = nil

    // MARK: - Related charts (hover popover)

    /// Charts grouped by canonical inputFiles key, loaded from library indices.
    var relatedChartsGrouped: [String: [WorkbenchResultReference]] = [:]
    @ObservationIgnored var relatedChartsTask: Task<Void, Never>?

    var relatedCharts: [WorkbenchResultReference]? {
        let charts = self.relatedCharts(for: tabs.activeTab)
        return charts.isEmpty ? nil : charts
    }

    var libraryRootURL: URL? {
        lastLibraryRootPath.isEmpty ? nil : URL(fileURLWithPath: lastLibraryRootPath)
    }

    // MARK: - Analysis Pack (vault integration)

    /// Vault reference, set by WorkbenchFeatureStore after init.
    @ObservationIgnored var vault: AnalysisVault?

    /// ID of the pack that was last saved or loaded. nil = fresh (unsaved) analysis.
    var activePackID: AnalysisPack.ID?

    /// Injected by WorkbenchFeatureStore. When set, overlayPackIDs forwards reads through it
    /// and all overlay mutations go through WorkbenchAnalysisOverlayRuntime.
    /// When nil, overlay state is unavailable and overlayPackIDs returns [].
    @ObservationIgnored weak var overlayRuntime: WorkbenchAnalysisOverlayRuntime?

    /// Ordered overlay IDs — forwarded from overlayRuntime when wired; empty when not wired.
    var overlayPackIDs: [AnalysisPack.ID] {
        overlayRuntime?.overlayIDs ?? []
    }

    /// Decoupled snapshots of overlay data — survive vault deletion.
    /// Workflow-specific content (sweeps, sampleKeys, sourceFiles) stays here,
    /// never in WorkbenchAnalysisOverlayRuntime.
    @ObservationIgnored var overlaySnapshots: [AnalysisPack.ID: OverlaySnapshot] = [:]

    var packWorkflowID: String { workflowID }
    var packInputFiles: [String] { cachedInputFiles }
    var packSampleKeys: [String] { cachedSampleKeys }
    var packRTFilePath: String? { cachedRTFilePath }
    var hasAnalysisResult: Bool { ingestionResult != nil }

    // MARK: - Workbench workspace projection

    var activeImageData: Data? { tabs.activeImageData }
    var activePdfData: Data? { tabs.activePdfData }
    var activeLayout: WorkbenchPlotLayout? { tabs.activeLayout }
    var activeLegendDragGeometry: PlotLegendDragGeometry? {
        switch tabs.activeTab {
        case .temperatureDependence:
            return tabs.output(for: .temperatureDependence).dualAxisLayout?.legendDragGeometry
        default:
            return tabs.activeLayout?.legendDragGeometry
        }
    }
    var seriesLabelOverrides: [String: String] { tabs.activeSeriesLabelOverrides }
    var activeSeriesOrder: [String]? {
        switch tabs.activeTab {
        case .fieldSweep1omega, .fieldSweep3omega:
            return fieldSweepSeriesOrder
        default:
            return tabs.activeState.seriesOrder
        }
    }
    var canReorderSeries: Bool { tabs.activeOutput.manifestPayload?.seriesReorderable ?? false }

    // MARK: - Task lifetimes

    @ObservationIgnored var analysisTask: Task<Void, Never>?
    @ObservationIgnored var _renderRevision: UInt64 = 0
    /// Supersedes only Scaling renders. Separate from `_renderRevision` so that redrawing another
    /// tab cannot drop the plot of an in-flight Scaling calculation.
    @ObservationIgnored var _scalingRenderRevision: UInt64 = 0
    /// Supersedes only Temperature Dependence (DualAxis) renders. It is deliberately separate from
    /// `_renderRevision`: an unrelated tab re-render must not drop an in-flight Temperature
    /// Dependence render, because nothing would ever re-issue it.
    @ObservationIgnored var _temperatureDependenceRevision: UInt64 = 0
    /// Incremented each time _runAnalysis starts. Captured by the analysis Task and
    /// checked before every tabs.setOutput inside renderThreeOmegaTab so that a
    /// cancelled/superseded analysis cannot write output after a newer one begins.
    @ObservationIgnored var _analysisRevision: UInt64 = 0
    @ObservationIgnored var scalingTask: Task<Void, Never>?

    deinit {
        analysisTask?.cancel()
        scalingTask?.cancel()
        relatedChartsTask?.cancel()
    }

    // MARK: - Field-sweep series order

    /// Canonical shared order for the AHE 1ω/3ω field-sweep tabs.
    /// 1ω takes precedence when both tabs still carry divergent legacy state.
    var fieldSweepSeriesOrder: [String]? {
        tabs.state(for: .fieldSweep1omega).seriesOrder ?? tabs.state(for: .fieldSweep3omega).seriesOrder
    }

    func setFieldSweepSeriesOrder(_ order: [String]?) {
        tabs.tabStates[.fieldSweep1omega, default: TabRenderState()].seriesOrder = order
        tabs.tabStates[.fieldSweep3omega, default: TabRenderState()].seriesOrder = order
    }
}
