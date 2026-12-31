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

    /// Returns what the user should know about the finished backup: empty when every original is archived.
    @MainActor
    static func backup(settings: LibrarySettings) async -> Result<String, Refusal> {
        switch locations(settings: settings) {
        case let .failure(refusal): return .failure(refusal)
        case let .success((rootURL, backupURL)):
            // Read the app's write lease here, on the caller's context, and hand it to the detached task:
            // a detached task does not inherit task-local lease bindings.
            let service = LibraryV2BackupService(lease: .shared)
            let archiveFolders = ArchiveRootSettings.folders(settings)
            return await Task.detached(priority: .utility) { () -> Result<String, Refusal> in
                do {
                    let snapshot = try service.createBackup(rootURL: rootURL, backupDirectory: backupURL, archiveFolders: archiveFolders)
                    let unarchived = try service.readManifest(at: snapshot).unarchivedOriginals
                    return .success(unarchived == 0 ? "" : " \(unarchived) measurement file(s) are in none of the folders under Archive Folders, so the backup holds them itself.")
                } catch {
                    return .failure(Refusal(text: "Backup failed: \(error.localizedDescription)"))
                }
            }.value
        }
    }
}
