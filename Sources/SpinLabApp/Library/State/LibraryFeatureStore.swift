import Foundation
import Observation
import SpinLabCore
import SpinLabDomain

/// Library route identity. Management and Search have their own Primary/Detail
/// pages; Sample Workspace still presents through the legacy Library page
/// until its Plots-first replacement lands.
enum LibraryRoute: Equatable {
    /// Library root.
    case management
    /// A specific Batch's samples.
    case sampleWorkspace(prefix: String, batchId: String)
    /// Cross-Batch parameter search.
    case search
    case trash
    case workflowGallery(workflowID: String)

    var isWorkflowGallery: Bool {
        if case .workflowGallery = self { return true }
        return false
    }
}

@MainActor
@Observable
final class LibraryFeatureStore {
    var currentRoute: LibraryRoute = .management
    var selectedWorkflowGalleryID: String?
    /// Set when a pending navigation could not proceed (e.g. Save failed).
    var libraryNavigationFailureMessage: String?
    /// Bumped when the Result Definition Catalog may have changed, so open Sample Results sections reload it.
    var resultCatalogRevision = 0

    // Route commit primitives. Only the navigation transaction in
    // `SpinLabAppState` calls these, after the dirty-draft guard has cleared.
    func selectWorkflowGallery(_ id: String) {
        currentRoute = .workflowGallery(workflowID: id)
        selectedWorkflowGalleryID = id
    }

    func selectManagement() {
        currentRoute = .management
    }

    func selectSearch() {
        currentRoute = .search
    }

    func selectTrash() {
        currentRoute = .trash
    }

    func selectSampleWorkspace(prefix: String, batchId: String) {
        currentRoute = .sampleWorkspace(prefix: prefix, batchId: batchId)
    }

    struct AppliedMeasurementsCacheEntry {
        var sidecarFingerprint: String
        var measurements: [AppliedMeasurement]
    }

    var librarySampleEditIsDirty: Bool {
        guard let draft = librarySampleEditDraft,
              let original = libraryState.sampleEditOriginalDraft else {
            return false
        }
        return draft != original
    }

    var canEditSelectedLibrarySample: Bool {
        selectedExistingDrawerSample() != nil
    }

    /// Permission gate of every Detail change: Detail acts on the selected Drawer sample, so without one nothing may
    /// change. Checked by the views and again inside each change.
    var canMutateLibraryDetailSelection: Bool {
        librarySelectedSampleId != nil
    }

    // Drawer selection — the sample chosen in the Existing Drawer / search list.
    // Owns the record that Detail editing/mutations always act on.
    var librarySelectedPrefix: String?
    var librarySelectedBatchId: String?
    var librarySelectedSampleId: String?

    var librarySettings: LibrarySettings
    /// Write-lease state of the open Library (task 3). Read-only when another SpinLab holds it.
    private(set) var libraryWriteState: LibraryWriteLease.State = .none
    /// Called after a writable Storage v2 Library was (re)opened and its pending operations recovered.
    @ObservationIgnored var onWritableV2LibraryOpened: ((URL) -> Void)?
    var isLibraryReadOnly: Bool {
        if case .readOnly = libraryWriteState { return true }
        return false
    }
    var libraryRootVerificationPath: String?
    var libraryRootVerificationMessage: String?
    var libraryBackupMessage: String?
    var libraryBackupError: String?
    var libraryExistingGroups: [String: [LibraryPreviewBatchGroup]] = [:]
    var libraryExistingBatchesByID: [String: LibraryBatch] = [:]
    var libraryTrashedSamples: [LibrarySample] = []
    var libraryExistingMessage: String?
    /// Unreadable source files found by the last read-only scan (reported, never repaired).
    var libraryReadIssues: [String] = []
    /// Set only by the explicit Sync button when the saved index is damaged but every source
    /// file is readable. Drives the recovery confirmation; nothing is written until confirmed.
    var libraryIndexRecoveryRootPath: String?
    var librarySelectionVersion: Int = 0
    /// Bumped after every Growth commit so views that read Growth records from disk (Detail layers) refresh.
    var growthRevision: Int = 0
    var libraryDrawerMessage: String?
    var libraryDrawerError: String?
    let conditionConversionGate = ConditionConversionGateState()
    var librarySampleEditDraft: LibrarySampleEditDraft?
    var librarySampleEditError: String?
    var librarySampleEditMessage: String?
    var librarySampleEditIsSaving: Bool = false
    /// Overview items for the currently displayed sample in LibraryDetailView.
    var plotsOverviewItems: [WorkflowGalleryItem] = []
    var libraryPendingSelectionChangePrompt: String?
    var libraryState = LibraryState()

    // MARK: - Workbench Results projection (V3.4.2)

    /// Most recent `WorkbenchResultsIndex` for the currently selected Library sample.
    /// Nil when no sample is selected, the library root is not set, or no results file exists.
    /// Updated each time the Library sample selection changes.
    var workbenchResults: WorkbenchResultsIndex? = nil

    // MARK: - Measurement Plot Index (v4.1.2.17)

    /// Reverse index mapping source measurement filename → chart identity keys.
    /// Stale keys (not present in `workbenchResults.references`) are filtered out in memory.
    /// Nil when no sample is selected, the root is not set, or no index file exists.
    var measurementPlotIndex: MeasurementPlotIndex? = nil

    // MARK: - Measurement Data projection (V3.4.3)

    /// Latest `WorkbenchMeasurementDataStore` for the currently selected Library sample.
    /// Nil when no sample is selected, root is not set, or no measurement data file exists.
    var measurementData: WorkbenchMeasurementDataStore? = nil

    // MARK: - Recompute stale banner (§3.1)

    var recomputeStaleCount: Int = 0

    // MARK: - Chart Asset Audit (v5.3.8)

    var chartAuditReport: ChartAssetAuditReport? = nil
    var isChartAuditRunning: Bool = false
    var chartAuditMessage: String? = nil
    var isShowingChartAudit: Bool = false

    // MARK: - Recompute preview panel (§3.2 / §3.3)

    var isShowingRecomputePreview: Bool = false
    var recomputeDiffItems: [RecomputeDiffItem] = []
    var isComputingRecomputePreview: Bool = false
    var recomputeApplyMessage: String? = nil
    var recomputeApplyError: String? = nil
    var isApplyingRecompute: Bool = false

    @ObservationIgnored
    var recomputeDismissedFingerprintByRoot: [String: String] = [:]

    @ObservationIgnored
    let librarySettingsStore: LibrarySettingsStore
    @ObservationIgnored
    let libraryStore: LibraryStore
    @ObservationIgnored
    let librarySampleEditService: LibrarySampleEditService
    @ObservationIgnored
    let librarySidecarService: any LibrarySidecarCapability
    @ObservationIgnored
    var appliedMeasurementsCacheBySampleID: [String: AppliedMeasurementsCacheEntry] = [:]
    @ObservationIgnored
    var measurementSetsPersistTask: Task<Void, Never>?

    // MARK: - Facade dependencies (injected via configureFacade)
    @ObservationIgnored
    var saveEditsUseCase: SaveLibrarySampleEditsUseCase?
    @ObservationIgnored
    var facadeLogger: AppLogger?
    @ObservationIgnored
    var onApplyExistingIndex: ((LibraryIndex) -> Void)?
    @ObservationIgnored
    var onCommitLibraryMutation: ((URL) -> Void)?
    @ObservationIgnored
    var onLoadExistingDrawers: (() -> Void)?
    @ObservationIgnored
    var onPresentError: ((AppError, String) -> Void)?
    @ObservationIgnored
    var onPersistInteractionSnapshot: (() -> Void)?

    init(
        librarySettingsStore: LibrarySettingsStore = LibrarySettingsStore(),
        libraryStore: LibraryStore = LibraryStore(),
        librarySampleEditService: LibrarySampleEditService = LibrarySampleEditService(),
        librarySidecarService: (any LibrarySidecarCapability)? = nil
    ) {
        self.librarySettingsStore = librarySettingsStore
        self.libraryStore = libraryStore
        self.librarySampleEditService = librarySampleEditService
        self.librarySidecarService = librarySidecarService ?? LibrarySidecarService(libraryStore: libraryStore)
        self.librarySettings = librarySettingsStore.load(); refreshLibraryWriteLease()
    }

    /// Takes (or re-evaluates) the process write lease for the configured Library, releasing any
    /// previous one. Must run before any Library write on open and whenever the root changes.
    func refreshLibraryWriteLease() {
        let rootURL = librarySettings.rootPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        libraryWriteState = LibraryMigrationGuard.acquire(LibraryWriteLease.shared, rootURL: rootURL)
        guard libraryWriteState == .writable, let rootURL else { conditionConversionGate.pendingPlan = nil; return }
        conditionConversionGate.apply(openOutcome: LibraryOpenTasks(libraryStore: libraryStore).run(rootURL: rootURL), onError: { libraryDrawerError = $0 })
        if case .v2 = LibraryLayoutRouter.resolve(rootURL: rootURL) { onWritableV2LibraryOpened?(rootURL) }
    }

    func configureFacade(
        saveEditsUseCase: SaveLibrarySampleEditsUseCase,
        appLogger: AppLogger,
        applyExistingIndex: @escaping (LibraryIndex) -> Void,
        commitLibraryMutation: @escaping (URL) -> Void,
        loadExistingDrawers: @escaping () -> Void,
        presentError: @escaping (AppError, String) -> Void,
        persistInteractionSnapshot: @escaping () -> Void
    ) {
        self.saveEditsUseCase = saveEditsUseCase
        self.facadeLogger = appLogger
        self.onApplyExistingIndex = applyExistingIndex
        self.onCommitLibraryMutation = commitLibraryMutation
        self.onLoadExistingDrawers = loadExistingDrawers
        self.onPresentError = presentError
        self.onPersistInteractionSnapshot = persistInteractionSnapshot
    }
}
