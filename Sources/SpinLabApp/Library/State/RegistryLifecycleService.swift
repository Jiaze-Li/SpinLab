import Foundation

struct RegistryLifecycleService {
    func installRegistry(from sourceURL: URL, managedStorage: LibraryArchiveScanService) throws -> URL {
        try managedStorage.installSampleRegistry(from: sourceURL)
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
