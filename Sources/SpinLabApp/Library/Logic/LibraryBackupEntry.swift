import Foundation
import SpinLabCore

/// The entry the Library State layer uses for backups: validates the two locations once, and takes a
/// Storage v2 snapshot off the main thread (WP0) so a caller cannot block the interface with it.
enum LibraryBackupEntry {
    struct Locations {
        let rootURL: URL
        let backupURL: URL
    }

    enum Refusal: Error { case message(String) }

    static func locations(settings: LibrarySettings) -> Result<Locations, Refusal> {
        guard let rootPath = settings.rootPath else { return .failure(.message("No Library Root selected.")) }
        guard let backupPath = settings.backupPath else { return .failure(.message("No Backup Path selected.")) }
        let rootURL = URL(fileURLWithPath: rootPath)
        let backupURL = URL(fileURLWithPath: backupPath)
        let root = rootURL.standardizedFileURL.path
        let backup = backupURL.standardizedFileURL.path
        if backup == root { return .failure(.message("Backup Path must be different from Library Root.")) }
        if backup.hasPrefix(root + "/") || root.hasPrefix(backup + "/") {
            return .failure(.message("Backup Path cannot overlap with Library Root."))
        }
        return .success(Locations(rootURL: rootURL, backupURL: backupURL))
    }

    /// Validates the locations, then backs up. Storage v1 keeps its mirror (on the main actor, as before);
    /// Storage v2 takes a verified snapshot folder off the main thread (asset commits wait while it runs).
    @MainActor
    static func backup(settings: LibrarySettings, store: LibraryStore) async -> Result<Void, Refusal> {
        let locations: Locations
        switch Self.locations(settings: settings) {
        case let .failure(refusal): return .failure(refusal)
        case let .success(found): locations = found
        }
        // Read the app's write lease here, on the caller's context, and hand it to the detached task:
        // a detached task does not inherit task-local lease bindings, and the same read-only refusal
        // as `syncBackup` must apply to the snapshot path.
        let lease = LibraryWriteLease.shared
        guard store.resolveLayout(at: locations.rootURL).isV2 else {
            return store.syncBackup(from: locations.rootURL, to: locations.backupURL)
                ? .success(()) : .failure(.message("Backup sync failed."))
        }
        guard lease.allowsWrite(to: locations.rootURL) else {
            return .failure(.message("Backup failed: \(V2BackupError.notWritableInstance.localizedDescription)"))
        }
        let externalItems = V2BackupExternalItem.items(from: settings)
        let outcome: Result<URL, Error> = await Task.detached(priority: .utility) {
            do {
                return .success(try LibraryV2BackupService(lease: lease).createBackup(
                    rootURL: locations.rootURL, backupDirectory: locations.backupURL, externalItems: externalItems
                ))
            } catch {
                return .failure(error)
            }
        }.value
        switch outcome {
        case .success: return .success(())
        case let .failure(error): return .failure(.message("Backup failed: \(error.localizedDescription)"))
        }
    }
}

extension LibraryBackupEntry.Refusal {
    var text: String {
        switch self { case let .message(text): return text }
    }
}
