import Foundation
import SpinLabDomain

/// Read-only loader for `ThreeOmegaBatchOverview` from the open standard (V2) Library.
struct ThreeOmegaBatchOverviewLoader {
    let service: LibraryAssetService

    init(service: LibraryAssetService = LibraryAssetService(libraryStore: LibraryStore())) {
        self.service = service
    }

    /// No Library Root configured: nothing to screen, and nothing failed.
    static func load(
        settings: LibrarySettings,
        recentImportSourceIDs: Set<String>,
        requestedScope: ThreeOmegaBatchOverview.ScopeKind?
    ) async -> ThreeOmegaBatchOverview.Snapshot {
        guard let rootPath = settings.rootPath, !rootPath.isEmpty else {
            return ThreeOmegaBatchOverview.Snapshot(activeScope: .merged, scopeChoices: [], rows: [])
        }
        return await Task.detached(priority: .utility) {
            LibraryRootAccess().withAccess(settings: settings) { rootURL in
                ThreeOmegaBatchOverviewLoader().snapshot(
                    rootURL: rootURL, recentImportSourceIDs: recentImportSourceIDs, requestedScope: requestedScope
                )
            }
        }.value
    }

    /// The overview of the Library at `rootURL`. A folder that cannot be opened, an unreadable layout and a
    /// catalog that cannot be listed are reported in `loadFailure`, never shown as an empty Library; a readable
    /// V1 or not yet initialized Library has no standard 3ω measurements and is empty without a failure.
    func snapshot(
        rootURL: URL, recentImportSourceIDs: Set<String>, requestedScope: ThreeOmegaBatchOverview.ScopeKind?,
        fileManager: FileManager = .default
    ) -> ThreeOmegaBatchOverview.Snapshot {
        func failed(_ reason: String) -> ThreeOmegaBatchOverview.Snapshot {
            ThreeOmegaBatchOverview.Snapshot(activeScope: .merged, scopeChoices: [], rows: [], loadFailure: reason)
        }
        do {
            _ = try fileManager.contentsOfDirectory(atPath: rootURL.path)
        } catch {
            return failed("The Library folder cannot be opened: \(error.localizedDescription)")
        }
        switch LibraryLayoutRouter.resolve(rootURL: rootURL, fileManager: fileManager) {
        case .v2:
            break
        case .v1, .uninitialized:
            return ThreeOmegaBatchOverview.Snapshot(activeScope: .merged, scopeChoices: [], rows: [])
        case let .invalid(error):
            return failed("The Library's layout cannot be read: \(error.localizedDescription)")
        }
        let catalog: MeasurementCatalog
        do {
            catalog = try service.listMeasurementCatalog(includeSourceOnly: false, rootURL: rootURL)
        } catch {
            return failed("The Library's measurements cannot be listed: \(error.localizedDescription)")
        }
        return ThreeOmegaBatchOverview.build(
            entries: catalog.datasets,
            recentImportSourceIDs: recentImportSourceIDs,
            requestedScope: requestedScope
        ) { entry in
            try service.resolveMeasurementInput(datasetID: entry.datasetID, rootURL: rootURL)
        }
    }
}
