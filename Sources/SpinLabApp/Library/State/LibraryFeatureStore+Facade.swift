import Foundation

@MainActor extension LibraryFeatureStore {

    // MARK: - Facade API (formerly LibraryFacade + LibraryCommandCoordinator)
    // These methods are the public interface for coordinated Library operations.
    // They wrap the detailed methods (which take explicit dependencies) with the
    // injected facade dependencies and cross-store callbacks.
    // Requires: configureFacade(...) must be called before any facade method is invoked.

    var isFacadeConfigured: Bool {
        saveEditsUseCase != nil
    }

    func assertFacadeConfigured(_ method: String = #function) {
        assert(isFacadeConfigured, "\(method) called before configureFacade()")
    }

    func syncLibraryFromFiles(offerRecovery: Bool = false) {
        assertFacadeConfigured()
        guard let outcome = syncLibraryFromFilesForCurrentRoot(offerRecovery: offerRecovery) else { return }
        onApplyExistingIndex?(outcome.syncedIndex)
        libraryRootVerificationMessage = outcome.summaryMessage
        libraryRootVerificationPath = outcome.rootPath
    }

    func confirmLibraryIndexRecovery() {
        assertFacadeConfigured()
        guard let outcome = recoverLibraryIndexForCurrentRoot() else { return }
        onApplyExistingIndex?(outcome.syncedIndex)
        libraryRootVerificationMessage = outcome.summaryMessage
        libraryRootVerificationPath = outcome.rootPath
    }

    func cancelLibraryIndexRecovery() {
        libraryIndexRecoveryRootPath = nil
        libraryRootVerificationMessage = "Recovery cancelled. The damaged index was not changed."
    }

    /// Deleting a batch is closed: it reports that and touches no file.
    func deleteExistingDrawer() {
        libraryDrawerMessage = nil
        libraryDrawerError = LibraryDrawerError.deletionDisabledMessage
    }

    /// Returns the real save outcome so callers (Save and Switch) can tell "sample file not saved" from
    /// "sample saved with a warning"; `nil` means the save could not even start.
    @discardableResult
    func saveLibrarySampleEdits() -> SaveLibrarySampleEditsOutcome? {
        assertFacadeConfigured()
        guard let saveEditsUseCase else { return nil }
        let outcome = saveLibrarySampleEdits(useCase: saveEditsUseCase)
        switch outcome {
        case let .success(rootURLForCommit, nonFatalError, message):
            if let rootURL = rootURLForCommit {
                onCommitLibraryMutation?(rootURL)
            }
            if let nonFatalError {
                onPresentError?(nonFatalError, "Saved with a Warning")
                facadeLogger?.warning(.library, "Library sample edit saved with a warning", metadata: [
                    "reason": nonFatalError.localizedDescription
                ])
            }
            facadeLogger?.info(.library, "Library sample edits saved", metadata: [
                "message": message
            ])
        case let .failure(error):
            onPresentError?(error, "Save Failed")
            facadeLogger?.error(.library, "Library sample edit failed", metadata: [
                "reason": error.localizedDescription
            ])
        }
        return outcome
    }
}
