import Foundation
import SpinLabCore

struct LibraryOpenOutcome {
    var errorMessage: String?
}

/// What has to happen on disk each time a Library is opened writable.
struct LibraryOpenTasks {
    let libraryStore: LibraryStore

    func run(rootURL: URL) -> LibraryOpenOutcome {
        if let reason = LibraryOpenGuard.blockReason(rootURL: rootURL) {
            return LibraryOpenOutcome(errorMessage: reason)
        }
        switch LibraryLayoutRouter.resolve(rootURL: rootURL) {
        case .v2:
            do {
                _ = try LibraryAssetService(libraryStore: libraryStore).recoverPendingOperations(rootURL: rootURL)
            } catch {
                log("Failed to recover pending V2 asset operations on open", rootURL: rootURL, error: error)
            }
            return LibraryOpenOutcome()
        case .v1:
            return LibraryOpenOutcome(errorMessage: LibraryOpenGuard.legacyReason)
        case let .invalid(error) where !LibraryLayoutRouter.setupPending(at: rootURL):
            return LibraryOpenOutcome(errorMessage: error.localizedDescription)
        case .uninitialized, .invalid:
            do {
                try libraryStore.ensureRootDirectories(at: rootURL)
            } catch {
                return LibraryOpenOutcome(errorMessage: error.localizedDescription)
            }
            return LibraryOpenOutcome(errorMessage: nil)
        }
    }

    private func log(_ message: String, rootURL: URL, error: Error) {
        AppLogger.shared.error(.library, message, metadata: [
            "rootPath": rootURL.path,
            "error": error.localizedDescription
        ])
    }
}
