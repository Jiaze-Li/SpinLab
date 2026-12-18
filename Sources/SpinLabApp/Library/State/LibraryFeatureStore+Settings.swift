import Foundation
import SpinLabCore

@MainActor extension LibraryFeatureStore {

    /// Derived fields mirror already-applied changes (Rules Book, registry or index), even if caching them fails.
    @discardableResult func saveSettings(derived: Bool = false, _ edit: (inout LibrarySettings) -> Void) -> Bool {
        var updated = librarySettings
        edit(&updated)
        do {
            try librarySettingsStore.save(updated)
            librarySettings = updated
            return true
        } catch {
            if derived { librarySettings = updated }
            onPresentError?(.io(error.localizedDescription), "Library Settings")
            return false
        }
    }

    @discardableResult func updateLibraryRoot(to url: URL) -> Bool {
        if let isolation = IsolatedLaunch.active, !isolation.authorizesLibraryRoot(url) {
            libraryRootVerificationMessage = "Isolated test mode: the Library Root is fixed and cannot be changed."
            return false
        }
        guard saveSettings({ settings in
            settings.rootPath = url.path
            settings.rootBookmarkData = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        }) else { return false }
        refreshLibraryWriteLease()
        (libraryRootVerificationPath, libraryRootVerificationMessage) = (nil, nil)
        return true
    }

    func updateLibraryBackupPath(to url: URL) {
        if let isolation = IsolatedLaunch.active, !isolation.authorizes(url) {
            libraryBackupError = "Isolated test mode: the backup path must stay inside the isolated test folders."
            return
        }
        if saveSettings({ $0.backupPath = url.path }) { libraryBackupError = nil }
    }

    func updateWebLibraryRepoPath(to url: URL) {
        if let isolation = IsolatedLaunch.active, !isolation.authorizes(url) { return }
        saveSettings { $0.webLibraryRepoPath = url.path }
    }

    /// An empty Rules Book list means no prefix filtering.
    func syncBatchPrefixesFromRulesBook(_ override: [String]? = nil) {
        let prefixes = override ?? BatchPrefixes.current()
        guard librarySettings.allowedBatchPrefixes != prefixes else { return }
        saveSettings(derived: true) { $0.allowedBatchPrefixes = prefixes }
    }

    func verifyLibraryRoot() {
        guard let rootPath = librarySettings.rootPath else {
            libraryRootVerificationMessage = "No Library Root selected."
            return
        }
        guard let verifyURL = libraryStore.verifyRoot(at: URL(fileURLWithPath: rootPath)) else {
            libraryRootVerificationMessage = "Failed to verify Library Root."
            return
        }
        libraryRootVerificationPath = verifyURL.path
        libraryRootVerificationMessage = "Library Root verified."
    }

    func syncLibraryBackup(formatSyncDate: @escaping (Date) -> String) {
        let settings = librarySettings
        libraryBackupError = nil
        if case let .failure(refusal) = LibraryBackupEntry.locations(settings: settings) { libraryBackupError = refusal.text; return }
        libraryBackupMessage = "Backup in progress."
        Task { [weak self, libraryStore] in
            let outcome = await LibraryBackupEntry.backup(settings: settings, store: libraryStore)
            guard let self else { return }
            switch outcome {
            case .success:
                let syncedAt = Date()
                guard saveSettings({ $0.backupLastSyncedAt = syncedAt }) else { libraryBackupMessage = nil; return }
                libraryBackupMessage = "Backup sync successful at \(formatSyncDate(syncedAt))."
            case let .failure(refusal): (libraryBackupMessage, libraryBackupError) = (nil, refusal.text)
            }
        }
    }

    func refreshLibraryBackupMessage(formatSyncDate: (Date) -> String) {
        guard let lastSyncedAt = librarySettings.backupLastSyncedAt else { return }
        libraryBackupMessage = "Backup sync successful at \(formatSyncDate(lastSyncedAt))."
    }
}
