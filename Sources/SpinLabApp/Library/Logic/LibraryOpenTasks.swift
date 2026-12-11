import Foundation
import SpinLabCore

/// What has to happen on disk each time a Library is opened writable.
struct LibraryOpenTasks {
    let libraryStore: LibraryStore

    /// Failures are logged; returns a message when the user has to be told.
    func run(rootURL: URL) -> String? {
        switch LibraryLayoutRouter.resolve(rootURL: rootURL) {
        case .v2:
            do {
                _ = try LibraryAssetService(libraryStore: libraryStore).recoverPendingOperations(rootURL: rootURL)
            } catch {
                log("Failed to recover pending V2 asset operations on open", rootURL: rootURL, error: error)
            }
            do {
                try SidecarConditionConversion(
                    rootURL: rootURL,
                    rulesConfigDirectoryURL: RuleLoader.currentBookPaths?.configDirectoryURL
                ).runIfNeeded()
            } catch {
                log("Failed to run one-time V2 Library condition conversion", rootURL: rootURL, error: error)
                return "Library one-time conversion could not all complete: \(error.localizedDescription)"
            }
        case .v1:
            do {
                try AlphaBetaUnitConversion(rootURL: rootURL).runIfNeeded()
                try SidecarConditionConversion(
                    rootURL: rootURL,
                    rulesConfigDirectoryURL: RuleLoader.currentBookPaths?.configDirectoryURL
                ).runIfNeeded()
            } catch {
                log("Failed to run V1 one-time Library conversions", rootURL: rootURL, error: error)
                return "Library one-time conversion could not all complete: \(error.localizedDescription)"
            }
        case .uninitialized, .invalid:
            break
        }
        return nil
    }

    private func log(_ message: String, rootURL: URL, error: Error) {
        AppLogger.shared.error(.library, message, metadata: [
            "rootPath": rootURL.path,
            "error": error.localizedDescription
        ])
    }
}
