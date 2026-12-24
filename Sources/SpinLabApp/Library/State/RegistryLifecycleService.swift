import Foundation

struct RegistryLifecycleService {
    func installRegistry(from sourceURL: URL, managedStorage: LibraryArchiveScanService) throws -> URL {
        try managedStorage.installSampleRegistry(from: sourceURL)
    }

    func loadSnapshot(
        from installedURL: URL,
        dataActor: any SpinLabDataActing
    ) async throws -> SampleRegistrySnapshot {
        try await dataActor.loadRegistrySnapshot(from: installedURL)
    }

    func resolveReloadSourceURL(
        librarySettings: LibrarySettings,
        resolveRegistrySourceURL: () -> URL?
    ) -> URL? {
        let fileManager = FileManager.default
        if let sourcePath = librarySettings.registrySourcePath,
           fileManager.fileExists(atPath: sourcePath) {
            return URL(fileURLWithPath: sourcePath)
        }
        return resolveRegistrySourceURL()
    }
}
