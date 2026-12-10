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
    /// True only after the user explicitly picked a Registry Preview sample in
    /// Management. Not persisted; cleared whenever Management is (re)entered or
    /// the user taps Back to Overview.
    var isManagementPreviewActive = false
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
        // Entering the Library root always starts at Overview; a Registry
        // Preview chosen earlier is never left behind.
        isManagementPreviewActive = false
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

    struct MutationCommitContext {
        var rootURL: URL
        var previewIndex: LibraryIndex?
    }

    struct AppliedMeasurementsCacheEntry {
        var snapshot: LibraryStore.SidecarSnapshot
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
        libraryActiveSelectionSource == .drawer && selectedExistingDrawerSample() != nil
    }

    /// Single permission gate for every Detail-reachable mutation: Detail may
    /// mutate the Drawer-owned record only while Drawer owns Detail focus.
    /// Browser-focused Detail is read-only, even for callbacks wired to a
    /// Browser-displayed sample — mutations always target Drawer state, so an
    /// accidentally-exposed UI callback must not be able to fire while
    /// Browser owns focus. Checked both here (view-gating) and again inside
    /// each mutation method (domain-layer gating).
    var canMutateLibraryDetailSelection: Bool {
        libraryActiveSelectionSource == .drawer
    }

    // Drawer selection — the sample chosen in the Existing Drawer / search list.
    // Owns the record that Detail editing/mutations always act on.
    var librarySelectedPrefix: String?
    var librarySelectedBatchId: String?
    var librarySelectedSampleId: String?

    // Browser selection — the sample chosen in the Registry/Preview tree.
    // Independent of the drawer triple above; browser navigation never
    // mutates drawer selection and vice versa.
    var libraryBrowserSelectedPrefix: String?
    var libraryBrowserSelectedBatchId: String?
    var libraryBrowserSelectedSampleId: String?

    // Detail-pane presentation/focus state: which of the two independent
    // selections above the Detail pane currently displays. Not an ownership
    // marker for a single shared selection.
    var libraryActiveSelectionSource: LibrarySelectionSource = .browser

    /// The sample id belonging to whichever selection is currently focused
    /// in the Detail pane. Used to load Detail-facing projections
    /// (Workbench Results / Measurement Data) without conflating the two panes.
    var currentSelectionSampleId: String? {
        switch libraryActiveSelectionSource {
        case .browser:
            return libraryBrowserSelectedSampleId
        case .drawer:
            return librarySelectedSampleId
        }
    }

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
    var libraryPreview: LibraryPreview?
    var libraryPreviewMessage: String?
    var libraryLastSyncedAt: Date?
    var librarySyncStatusMessage: String?
    var libraryPreviewWarnings: [LibraryWarning] = []
    var libraryPreviewGroups: [String: [LibraryPreviewBatchGroup]] = [:]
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
    var libraryRefreshReview: LibraryRefreshReview?
    var libraryBatchSyncStatusByID: [String: LibrarySyncBatchStatus] = [:]
    var librarySampleSyncChangesByID: [String: [LibraryFieldChange]] = [:]
    var libraryBatchSyncChangesByID: [String: [LibraryFieldChange]] = [:]
    var librarySampleEditDraft: LibrarySampleEditDraft?
    var librarySampleEditError: String?
    var librarySampleEditMessage: String?
    var librarySampleEditIsSaving: Bool = false
    /// Overview items for the currently displayed sample in LibraryDetailView.
    var plotsOverviewItems: [WorkflowGalleryItem] = []
    var libraryPendingSelectionChangePrompt: String?
    var libraryGlobalManualLogs: [LibraryManualUpdateLogEntry] = []
    var libraryGlobalManualLogError: String?
    var libraryGlobalManualLogMessage: String?
    var libraryMetadataSyncLogs: [LibraryMetadataSyncLogEntry] = []
    var libraryMetadataSyncLogError: String?
    var libraryMetadataSyncLogMessage: String?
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

    /// Condition alias book loaded from `_spinlab/condition_aliases.json` at the library root.
    /// Nil when the file is absent or fails to load (best-effort, non-fatal per Adj-5).
    var conditionAliasBook: ConditionAliasBook? = nil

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

    // MARK: - Obsidian → Registry import preview (Phase 5B)

    var isShowingRegistryGrowthImportSheet: Bool = false
    var registryGrowthImportPlan: RegistryGrowthImportPlan?
    var registryGrowthImportSelectedReadyBatchIds: Set<String> = []
    var registryGrowthImportSelectedFilter: RegistryGrowthImportPresentation.Filter = .ready
    var registryGrowthImportSelectedItemId: String?
    var isRegistryGrowthImportPreviewLoading: Bool = false
    var isRegistryGrowthImportApplying: Bool = false
    var registryGrowthImportError: String?
    var registryGrowthImportMessage: String?
    var registryGrowthImportNeedsRefresh: Bool = false
    var registryGrowthImportLastApplyResult: RegistryGrowthApplyResult?
    /// Transient, per-preview Existing field edits (Phase 5C) — batchId →
    /// column header → user-confirmed Final value. Only ever holds entries
    /// where Final differs from the plan's `registryValue` for that field
    /// (spec §5/§10: "Final == Registry value → no mutation"); resetting a
    /// field to its Registry value removes its entry entirely. Never
    /// persisted — cleared on sheet close, preview refresh, and apply.
    var registryGrowthImportExistingFieldEdits: [String: [String: String]] = [:]

    @ObservationIgnored
    var recomputeDismissedFingerprintByRoot: [String: String] = [:]

    @ObservationIgnored
    let librarySettingsStore: LibrarySettingsStore
    @ObservationIgnored
    let libraryStore: LibraryStore
    @ObservationIgnored
    let libraryLogger: LibraryLogger
    @ObservationIgnored
    let libraryDiffEngine: LibraryDiffEngine
    @ObservationIgnored
    let librarySampleEditService: LibrarySampleEditService
    @ObservationIgnored
    let librarySidecarService: any LibrarySidecarCapability
    @ObservationIgnored
    let libraryRegistrySyncService: LibraryRegistrySyncService
    @ObservationIgnored
    lazy var librarySyncService = LibrarySyncService(libraryStore: libraryStore, libraryDiffEngine: libraryDiffEngine)
    @ObservationIgnored
    var appliedMeasurementsCacheBySampleID: [String: AppliedMeasurementsCacheEntry] = [:]
    @ObservationIgnored
    var measurementSetsPersistTask: Task<Void, Never>?

    // MARK: - Facade dependencies (injected via configureFacade)
    @ObservationIgnored
    var mutationService: LibraryMutationService?
    @ObservationIgnored
    var saveEditsUseCase: SaveLibrarySampleEditsUseCase?
    @ObservationIgnored
    var facadeLogger: AppLogger?
    @ObservationIgnored
    var resolveRegistrySourceURL: (() -> URL?)?
    @ObservationIgnored
    var onApplyExistingIndex: ((LibraryIndex) -> Void)?
    @ObservationIgnored
    var onRefreshActionablePreviewGroups: ((LibraryDiff?, LibraryIndex?) -> Void)?
    @ObservationIgnored
    var onCommitLibraryMutation: ((URL, LibraryIndex?) -> Void)?
    @ObservationIgnored
    var onLoadExistingDrawers: (() -> Void)?
    @ObservationIgnored
    var onPresentError: ((AppError, String) -> Void)?
    @ObservationIgnored
    var onPersistInteractionSnapshot: (() -> Void)?
    @ObservationIgnored
    var onReloadSampleRegistry: (() -> Void)?

    init(
        librarySettingsStore: LibrarySettingsStore = LibrarySettingsStore(),
        libraryStore: LibraryStore = LibraryStore(),
        libraryLogger: LibraryLogger = LibraryLogger(),
        libraryDiffEngine: LibraryDiffEngine = LibraryDiffEngine(),
        librarySampleEditService: LibrarySampleEditService = LibrarySampleEditService(),
        librarySidecarService: (any LibrarySidecarCapability)? = nil,
        libraryRegistrySyncService: LibraryRegistrySyncService? = nil
    ) {
        self.librarySettingsStore = librarySettingsStore
        self.libraryStore = libraryStore
        self.libraryLogger = libraryLogger
        self.libraryDiffEngine = libraryDiffEngine
        self.librarySampleEditService = librarySampleEditService
        self.librarySidecarService = librarySidecarService ?? LibrarySidecarService(libraryStore: libraryStore)
        self.libraryRegistrySyncService = libraryRegistrySyncService ?? LibraryRegistrySyncService(libraryStore: libraryStore)
        self.librarySettings = librarySettingsStore.load()
        refreshLibraryWriteLease()
    }

    /// Takes (or re-evaluates) the process write lease for the configured Library, releasing any
    /// previous one. Must run before any Library write on open and whenever the root changes.
    func refreshLibraryWriteLease() {
        let rootURL = librarySettings.rootPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        libraryWriteState = LibraryWriteLease.shared.acquire(rootURL: rootURL)
        if libraryWriteState == .writable, let rootURL, case .v2 = LibraryLayoutRouter.resolve(rootURL: rootURL) {
            do {
                _ = try LibraryAssetService(libraryStore: libraryStore).recoverPendingOperations(rootURL: rootURL)
            } catch {
                AppLogger.shared.error(.library, "Failed to recover pending V2 asset operations on open", metadata: [
                    "rootPath": rootURL.path,
                    "error": error.localizedDescription
                ])
            }
            onWritableV2LibraryOpened?(rootURL)
        }
        if libraryWriteState == .writable, let rootURL, case .v1 = LibraryLayoutRouter.resolve(rootURL: rootURL) {
            do {
                try AlphaBetaUnitConversion(rootURL: rootURL).runIfNeeded()
            } catch {
                AppLogger.shared.error(.library, "Failed to convert saved 3ω α/β to physical units", metadata: [
                    "rootPath": rootURL.path,
                    "error": error.localizedDescription
                ])
                libraryDrawerError = "Saved 3ω α/β could not all be converted to physical units: \(error.localizedDescription)"
            }
        }
    }

    func configureFacade(
        mutationService: LibraryMutationService,
        saveEditsUseCase: SaveLibrarySampleEditsUseCase,
        appLogger: AppLogger,
        resolveRegistrySourceURL: @escaping () -> URL?,
        applyExistingIndex: @escaping (LibraryIndex) -> Void,
        refreshActionablePreviewGroups: @escaping (LibraryDiff?, LibraryIndex?) -> Void,
        commitLibraryMutation: @escaping (URL, LibraryIndex?) -> Void,
        loadExistingDrawers: @escaping () -> Void,
        presentError: @escaping (AppError, String) -> Void,
        persistInteractionSnapshot: @escaping () -> Void,
        reloadSampleRegistry: @escaping () -> Void = {}
    ) {
        self.mutationService = mutationService
        self.saveEditsUseCase = saveEditsUseCase
        self.facadeLogger = appLogger
        self.resolveRegistrySourceURL = resolveRegistrySourceURL
        self.onApplyExistingIndex = applyExistingIndex
        self.onRefreshActionablePreviewGroups = refreshActionablePreviewGroups
        self.onCommitLibraryMutation = commitLibraryMutation
        self.onLoadExistingDrawers = loadExistingDrawers
        self.onPresentError = presentError
        self.onPersistInteractionSnapshot = persistInteractionSnapshot
        self.onReloadSampleRegistry = reloadSampleRegistry
    }
}
