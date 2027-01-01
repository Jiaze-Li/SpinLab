import Foundation
import SpinLabCore

/// The entry the Library State layer uses for backups: validates the two locations once, and takes the
/// snapshot off the main thread so a caller cannot block the interface with it.
enum LibraryBackupEntry {
    struct Refusal: Error { let text: String }

    static func locations(settings: LibrarySettings) -> Result<(rootURL: URL, backupURL: URL), Refusal> {
        guard let rootPath = settings.rootPath else { return .failure(Refusal(text: "No Library Root selected.")) }
        guard let backupPath = settings.backupPath else { return .failure(Refusal(text: "No Backup Path selected.")) }
        let rootURL = URL(fileURLWithPath: rootPath)
        let backupURL = URL(fileURLWithPath: backupPath)
        let root = rootURL.standardizedFileURL.path
        let backup = backupURL.standardizedFileURL.path
        if backup == root || backup.hasPrefix(root + "/") || root.hasPrefix(backup + "/") {
            return .failure(Refusal(text: "Backup Path cannot overlap with Library Root."))
        }
        return .success((rootURL, backupURL))
    }

    struct Check {
        let root: String?
        let version: URL
        let time: Date
        var receipt: LibraryV2BackupService.Receipt?
    }

    /// A manifest name alone cannot prove local protection after failure or restart.
    static func lastBackup(settings: LibrarySettings, confirmed: Check? = nil, service: LibraryV2BackupService = .init()) -> Date? {
        guard let root = settings.rootURL, let path = settings.backupPath else { return nil }
        guard let last = service.latestSnapshot(root: root, in: URL(fileURLWithPath: path)) else {
            guard let confirmed, let receipt = confirmed.receipt, confirmed.root == settings.rootPath,
                  confirmed.version.deletingLastPathComponent().path == path,
                  LibraryV2BackupService.Receipt(root: root, snapshot: confirmed.version) == receipt else { return nil }
            return confirmed.time
        }
        if last.lastPathComponent.hasPrefix(FrozenSnapshot.prefix) {
            guard let confirmed, confirmed.root == settings.rootPath, confirmed.version.path == last.path else { return nil }
            return confirmed.time
        }
        return LibraryV2BackupService.date(of: last)
    }

    static func lookup(settings: LibrarySettings, confirmed: Check?) async -> (date: Date?, notice: String) {
        await Task.detached(priority: .utility) {
            let service = LibraryV2BackupService()
            let date = lastBackup(settings: settings, confirmed: confirmed, service: service)
            return (date, service.notice)
        }.value
    }

    @MainActor
    static func backup(settings: LibrarySettings) async -> Result<(LibraryV2BackupService.Outcome, String), Refusal> {
        switch locations(settings: settings) {
        case let .failure(refusal): return .failure(refusal)
        case let .success((rootURL, backupURL)):
            // Read the app's write lease here, on the caller's context, and hand it to the detached task:
            // a detached task does not inherit task-local lease bindings.
            let service = LibraryV2BackupService(lease: .shared)
            return await Task.detached(priority: .utility) { () -> Result<(LibraryV2BackupService.Outcome, String), Refusal> in
                do {
                    let outcome = try service.sync(rootURL: rootURL, backupDirectory: backupURL)
                    return .success((outcome, service.notice))
                } catch {
                    return .failure(Refusal(text: "Backup failed: \(error.localizedDescription)" + service.notice))
                }
            }.value
        }
    }
}
