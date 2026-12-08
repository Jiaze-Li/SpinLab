import Foundation
import Observation

@MainActor
@Observable
final class LibraryViewModel {
    @ObservationIgnored
    private weak var appState: (any LibraryAppContext)?

    func bindActions(from appState: any LibraryAppContext) {
        self.appState = appState
    }

    // MARK: - Action forwarding (cross-store coordination via AppState)

    func saveAndContinuePendingSelectionChange() {
        appState?.saveAndContinuePendingLibrarySelectionChange()
    }

    func discardAndContinuePendingSelectionChange() {
        appState?.discardAndContinuePendingLibrarySelectionChange()
    }

    func validateLibraryCacheOnAppear() {
        appState?.validateLibraryCacheOnAppear()
    }

    func syncLibraryBackup() {
        appState?.syncLibraryBackup()
    }


    func syncLibraryFromRegistry() {
        appState?.syncLibraryFromRegistry()
    }

    func applyPreparedLibrarySyncReview() {
        appState?.applyPreparedLibrarySyncReview()
    }

    func applySelectedRegistryDiff(batchId: String?) {
        appState?.applySelectedRegistryDiff(batchId: batchId)
    }

    func selectBrowserSample() {
        appState?.selectBrowserSample()
    }

    func selectExistingDrawer(prefix: String, batchId: String, sampleId: String?) {
        appState?.navigate(to: .libraryDrawer(prefix: prefix, batchId: batchId, sampleId: sampleId))
    }

    func updateLibraryRoot(to url: URL) {
        appState?.updateLibraryRoot(to: url)
    }

    func loadSampleRegistry(from url: URL) {
        appState?.loadSampleRegistry(from: url)
    }

    func reloadSampleRegistry() {
        appState?.reloadSampleRegistry()
    }

    func persistInteractionState(_ state: LibraryInteractionState) {
        appState?.updateLibraryViewInteractionState(state, source: "libraryInteractionState")
    }

    func restoredInteractionState() -> LibraryInteractionState {
        appState?.libraryViewInteractionState() ?? LibraryInteractionState()
    }
}
