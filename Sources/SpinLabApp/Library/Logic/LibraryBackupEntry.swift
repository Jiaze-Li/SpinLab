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

    /// When the newest snapshot in the Backup Path was made. The folder decides, not a remembered date, so a new or
    /// emptied Backup Path counts as not backed up.
    static func lastBackup(settings: LibrarySettings) -> Date? {
        guard let path = settings.backupPath else { return nil }
        return LibraryV2BackupService().listBackups(in: URL(fileURLWithPath: path)).first.flatMap(LibraryV2BackupService.date(of:))
    }

    @MainActor
    static func backup(settings: LibrarySettings) async -> Result<Void, Refusal> {
        switch locations(settings: settings) {
        case let .failure(refusal): return .failure(refusal)
        case let .success((rootURL, backupURL)):
            // Read the app's write lease here, on the caller's context, and hand it to the detached task:
            // a detached task does not inherit task-local lease bindings.
            let service = LibraryV2BackupService(lease: .shared)
            return await Task.detached(priority: .utility) { () -> Result<Void, Refusal> in
                do {
                    try service.createBackup(rootURL: rootURL, backupDirectory: backupURL)
                    return .success(())
                } catch {
                    return .failure(Refusal(text: "Backup failed: \(error.localizedDescription)"))
                }
            }.value
        }
    }
}
