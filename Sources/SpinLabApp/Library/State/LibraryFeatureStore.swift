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
}

@MainActor
@Observable
final class LibraryFeatureStore {
    var currentRoute: LibraryRoute = .management
    /// Bumped when the Result Definition Catalog may have changed, so open Sample Results sections reload it.
    var resultCatalogRevision = 0

    // Route commit primitives. Only the navigation transaction in
    // `SpinLabAppState` calls these, after the dirty-draft guard has cleared.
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
    let libraryBackup = LibraryBackupRun()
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
    var librarySampleEditDraft: LibrarySampleEditDraft?
    var librarySampleEditError: String?
    var librarySampleEditMessage: String?
    var librarySampleEditIsSaving: Bool = false
    var libraryPendingSelectionChangePrompt: String?
    var libraryState = LibraryState()

    @ObservationIgnored
    let librarySettingsStore: LibrarySettingsStore
    @ObservationIgnored
    let libraryStore: LibraryStore
    @ObservationIgnored
    let librarySampleEditService: LibrarySampleEditService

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
        librarySampleEditService: LibrarySampleEditService = LibrarySampleEditService()
    ) {
        self.librarySettingsStore = librarySettingsStore
        self.libraryStore = libraryStore
        self.librarySampleEditService = librarySampleEditService
        self.librarySettings = librarySettingsStore.load(); refreshLibraryWriteLease()
    }

    /// Takes (or re-evaluates) the process write lease for the configured Library, releasing any
    /// previous one. Must run before any Library write on open and whenever the root changes.
    func refreshLibraryWriteLease() {
        let rootURL = librarySettings.rootPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        libraryWriteState = LibraryOpenGuard.acquire(LibraryWriteLease.shared, rootURL: rootURL)
        let outcome = LibraryOpenTasks(libraryStore: libraryStore).open(rootURL: rootURL, state: libraryWriteState)
        libraryDrawerError = outcome.errorMessage
        if let root = outcome.openedRoot { onWritableV2LibraryOpened?(root) }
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
