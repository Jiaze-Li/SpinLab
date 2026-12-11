import Foundation
import SpinLabCore

@MainActor extension LibraryFeatureStore {

    func updateLibraryRoot(to url: URL) {
        if let isolation = IsolatedLaunch.active, !isolation.authorizesLibraryRoot(url) {
            libraryRootVerificationMessage = "Isolated test mode: the Library Root is fixed and cannot be changed."
            return
        }
        librarySettings.rootPath = url.path
        refreshLibraryWriteLease()
        librarySettings.rootBookmarkData = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        librarySettingsStore.save(librarySettings)
        libraryRootVerificationPath = nil
        libraryRootVerificationMessage = nil
    }

    func updateLibraryBackupPath(to url: URL) {
        if let isolation = IsolatedLaunch.active, !isolation.authorizes(url) {
            libraryBackupError = "Isolated test mode: the backup path must stay inside the isolated test folders."
            return
        }
        librarySettings.backupPath = url.path
        librarySettingsStore.save(librarySettings)
        libraryBackupError = nil
    }

    func updateWebLibraryRepoPath(to url: URL) {
        if let isolation = IsolatedLaunch.active, !isolation.authorizes(url) {
            return
        }
        librarySettings.webLibraryRepoPath = url.path
        librarySettingsStore.save(librarySettings)
    }

    /// The Rules Book is the only list of batch prefixes: the library settings copy follows it
    /// (an empty Rules Book list means no prefix filtering, as before).
    func syncBatchPrefixesFromRulesBook(_ override: [String]? = nil) {
        let prefixes = override ?? BatchPrefixes.current()
        guard librarySettings.allowedBatchPrefixes != prefixes else { return }
        librarySettings.allowedBatchPrefixes = prefixes
        librarySettingsStore.save(librarySettings)
    }

    func verifyLibraryRoot() {
        guard let rootPath = librarySettings.rootPath else {
            libraryRootVerificationMessage = "No Library Root selected."
            return
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        guard let verifyURL = libraryStore.verifyRoot(at: rootURL) else {
            libraryRootVerificationMessage = "Failed to verify Library Root."
            return
        }
        libraryRootVerificationPath = verifyURL.path
        libraryRootVerificationMessage = "Library Root verified."
    }

    func syncLibraryBackup(formatSyncDate: @escaping (Date) -> String) {
        libraryBackupError = nil
        // The two locations are checked at once, so a wrong setting is reported without waiting for a task.
        if case let .failure(refusal) = LibraryBackupEntry.locations(settings: librarySettings) {
            libraryBackupError = refusal.text
            return
        }
        libraryBackupMessage = "Backup in progress."
        let settings = librarySettings
        Task { [weak self, libraryStore] in
            let outcome = await LibraryBackupEntry.backup(settings: settings, store: libraryStore)
            guard let self else { return }
            switch outcome {
            case .success:
                let syncedAt = Date()
                librarySettings.backupLastSyncedAt = syncedAt
                librarySettingsStore.save(librarySettings)
                libraryBackupMessage = "Backup sync successful at \(formatSyncDate(syncedAt))."
            case let .failure(refusal):
                libraryBackupMessage = nil
                libraryBackupError = refusal.text
            }
        }
    }

    func refreshLibraryBackupMessage(formatSyncDate: (Date) -> String) {
        guard let lastSyncedAt = librarySettings.backupLastSyncedAt else {
            return
        }
        libraryBackupMessage = "Backup sync successful at \(formatSyncDate(lastSyncedAt))."
    }
}
