import Foundation
import Observation

/// Library's cross-pane shared state — the state that genuinely needs one
/// identity visible from both `LibraryPrimaryView` and `LibraryDetailView`
/// (rendered in separate `NSHostingView`s under `AppWorkspaceShell`).
///
/// Only state with a real cross-pane reason lives here:
/// - dialogs/sheets triggered from Detail but presented from Primary
/// - disclosure state rendered only in Detail but persisted by Primary's
///   interaction-state effect
/// - preview-derived data computed by Primary's effects and read by Detail
///
/// Everything else (search fields, section-collapse flags that are both set
/// and read within one pane, transient task handles) stays local `@State` on
/// the pane that owns it — see `LibraryPrimaryView`/`LibraryDetailView`.
@MainActor
@Observable
final class LibraryWorkspaceState {
    let viewModel = LibraryViewModel()
    let galleryState = WorkflowGalleryState()
    // Measurement corrections and deletions in Detail can invalidate the primary plot grid.
    var measurementRevision = 0

    // MARK: - Dialogs/sheets set in Detail, presented from Primary

    var isShowingSampleChangeLog = false
    var isShowingGlobalManualLog = false
    var isShowingMetadataSyncLog = false
    var conditionDetailMeasurement: AppliedMeasurement?

    // MARK: - Detail-rendered, Primary-persisted interaction state

    var isMetadataSectionExpanded = true
    var expandedWorkflows: Set<String> = []
    var expandedSets: Set<String> = []
    var expandedUncategorized: Set<String> = []

    // MARK: - Computed by Primary's effects, read by both panes

    var previewDerivedData = PreviewDerivedData()

    // MARK: - Persisted interaction fields (owned here so the stable lifecycle
    // owner can restore/persist them without the Primary view being mounted)

    var isLibrarySettingsExpanded = true
    var isRegistryWorkspaceExpanded = true
    var isSearchWorkspaceExpanded = true
    var searchBatchIdText = ""
    var searchSubstrateText = ""
    var searchKeywordText = ""
    var searchOxygenText = ""
    var searchTemperatureText = ""
    var searchEnergyText = ""
    var searchOxygenToleranceText = ""
    var searchTemperatureToleranceText = ""
    var searchEnergyToleranceText = ""
    var searchHasExecuted = false

    // MARK: - Search (page-local, not persisted)

    /// Matches for the current filters. Rebuilt on demand; never persisted.
    var searchMatchedResults: [SearchResultItem] = []
    /// Stable identity of the result being previewed. Search-local: never
    /// aliases Drawer or Browser selection.
    var searchPreviewTarget: SearchPreviewTarget?

    // MARK: - Lifecycle bookkeeping (not observed)

    @ObservationIgnored var hasStarted = false
    @ObservationIgnored var interactionPersistTask: Task<Void, Never>?
    /// Counts completed `start` runs; lifecycle tests assert it never exceeds 1.
    @ObservationIgnored private(set) var startCount = 0

    func markStarted() {
        startCount += 1
        hasStarted = true
    }
}

/// Identity-only handle for the Search preview. The sample itself is always
/// resolved from current Library data so a stale copy is never shown.
struct SearchPreviewTarget: Equatable, Hashable {
    let prefix: String
    let batchId: String
    let sampleId: String
}

struct PreviewDerivedData {
    var previewPrefixes: [String] = []
    var previewGroupsForSelectedPrefix: [LibraryPreviewBatchGroup] = []
}

extension LibraryWorkspaceState {
    func selectedBatchSamples(_ appState: any LibraryAppContext) -> [LibrarySample] {
        guard let batchId = appState.library.libraryBrowserSelectedBatchId else { return [] }
        return previewDerivedData.previewGroupsForSelectedPrefix
            .first(where: { $0.batchId == batchId })?.samples ?? []
    }

    func selectedExistingSample(_ appState: any LibraryAppContext) -> LibrarySample? {
        guard let prefix = appState.library.librarySelectedPrefix,
              let batchId = appState.library.librarySelectedBatchId,
              let sampleId = appState.library.librarySelectedSampleId else {
            return nil
        }
        let groups = appState.library.libraryExistingGroups[prefix] ?? []
        let samples = groups.first(where: { $0.batchId == batchId })?.samples ?? []
        return samples.first(where: { $0.id == sampleId })
    }

    func selectedExistingBatchSamples(_ appState: any LibraryAppContext) -> [LibrarySample] {
        guard let prefix = appState.library.librarySelectedPrefix,
              let batchId = appState.library.librarySelectedBatchId else {
            return []
        }
        let groups = appState.library.libraryExistingGroups[prefix] ?? []
        return groups.first(where: { $0.batchId == batchId })?.samples ?? []
    }

    func selectionEntry(_ appState: any LibraryAppContext) -> SelectionEntry {
        SelectionEntry(
            source: appState.library.libraryActiveSelectionSource,
            browserSampleId: appState.library.libraryBrowserSelectedSampleId,
            drawerPrefix: appState.library.librarySelectedPrefix,
            drawerBatchId: appState.library.librarySelectedBatchId,
            drawerSampleId: appState.library.librarySelectedSampleId
        )
    }

    func resolveSelectedSample(from entry: SelectionEntry, appState: any LibraryAppContext) -> LibrarySample? {
        switch entry.source {
        case .browser:
            guard let sampleId = entry.browserSampleId else {
                return nil
            }
            return selectedBatchSamples(appState).first(where: { $0.id == sampleId })
        case .drawer:
            return selectedExistingSample(appState)
        }
    }

    func selectedSample(_ appState: any LibraryAppContext) -> LibrarySample? {
        resolveSelectedSample(from: selectionEntry(appState), appState: appState)
    }
}
