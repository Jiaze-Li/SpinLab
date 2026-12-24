import Foundation
import SpinLabCore

struct RegistryLoadContext {
    var installedURL: URL
    var sourceURL: URL?
    var registryState: SampleRegistryIndexing
}

typealias RegistryLoadOutcome = WorkflowOutcome<RegistryLoadContext>
typealias RegistryReloadOutcome = ReloadWorkflowOutcome<RegistryLoadContext>

@MainActor
struct RegistryCoordinator {
    func refreshRoutingRuleMetadata(
        inboxStore: any RoutingRuleMetadataRefreshing,
        forceReload: Bool
    ) -> RuleLoader.LoadResult {
        inboxStore.refreshRoutingRuleMetadata(forceReload: forceReload)
    }

    func loadSampleRegistry(
        from sourceURL: URL,
        managedStorage: LibraryArchiveScanService,
        registryLifecycleService: RegistryLifecycleService,
        dataActor: any SpinLabDataActing
    ) async -> RegistryLoadOutcome {
        let installedURL: URL
        do {
            installedURL = try registryLifecycleService.installRegistry(from: sourceURL, managedStorage: managedStorage)
        } catch {
            return .failure(AppError.from(error, fallback: "Failed to install sample registry."))
        }

        do {
            let snapshot = try await registryLifecycleService.loadSnapshot(
                from: installedURL,
                dataActor: dataActor
            )
            let registryState = SnapshotSampleRegistryIndex(snapshot: snapshot)
            return .success(
                RegistryLoadContext(
                    installedURL: installedURL,
                    sourceURL: sourceURL,
                    registryState: registryState
                )
            )
        } catch {
            return .failure(AppError.from(error, fallback: "Failed to load sample registry."))
        }
    }

    func reloadSampleRegistry(
        librarySettings: LibrarySettings,
        resolveRegistrySourceURL: () -> URL?,
        registryLifecycleService: RegistryLifecycleService,
        dataActor: any SpinLabDataActing
    ) async -> RegistryReloadOutcome {
        guard let fallbackURL = registryLifecycleService.resolveReloadSourceURL(
            librarySettings: librarySettings,
            resolveRegistrySourceURL: resolveRegistrySourceURL
        ) else {
            return .unavailable
        }

        if librarySettings.registrySourcePath == fallbackURL.path {
            return .forward(fallbackURL)
        }

        do {
            let snapshot = try await registryLifecycleService.loadSnapshot(
                from: fallbackURL,
                dataActor: dataActor
            )
            let registryState = SnapshotSampleRegistryIndex(snapshot: snapshot)
            return .success(
                RegistryLoadContext(
                    installedURL: fallbackURL,
                    sourceURL: nil,
                    registryState: registryState
                )
            )
        } catch {
            return .failure(AppError.from(error, fallback: "Failed to reload sample registry."))
        }
    }
}
