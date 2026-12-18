import Foundation
import SpinLabCore

extension IsolatedLaunch.Configuration {
    /// Forces the Library Root and strips anything that could redirect to
    /// production (bookmarks, paths outside the isolated roots).
    func enforced(on settings: LibrarySettings) -> LibrarySettings {
        var result = settings
        result.rootPath = libraryRoot.path
        result.rootBookmarkData = nil
        func keepIfAuthorized(_ value: String?) -> String? {
            guard let value, !value.isEmpty else { return nil }
            return authorizes(URL(fileURLWithPath: value)) ? value : nil
        }
        result.registryInternalPath = keepIfAuthorized(result.registryInternalPath)
        result.registrySourcePath = keepIfAuthorized(result.registrySourcePath)
        result.backupPath = keepIfAuthorized(result.backupPath)
        result.obsidianExperimentVaultPath = keepIfAuthorized(result.obsidianExperimentVaultPath)
        result.webLibraryRepoPath = keepIfAuthorized(result.webLibraryRepoPath)
        result.archiveRootsByPrefix = result.archiveRootsByPrefix?.filter { keepIfAuthorized($0.value) != nil }
        return result
    }
}
