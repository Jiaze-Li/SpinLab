import Foundation
import Observation
import SpinLabCore

/// The Sync Backup button's run: at most one at a time, and what the page says about it.
@MainActor @Observable
final class LibraryBackupRun {
    private(set) var isRunning = false
    var message: String?
    var error: String?

    /// Starts a backup, unless one is still running. `onSuccess` gets the time it ended. Returns the started run.
    @discardableResult
    func start(
        settings: LibrarySettings, formatSyncDate: @escaping (Date) -> String, onSuccess: @escaping @MainActor (Date) -> Void
    ) -> Task<Void, Never>? {
        guard !isRunning else { return nil }
        error = nil
        if case let .failure(refusal) = LibraryBackupEntry.locations(settings: settings) { error = refusal.text; return nil }
        isRunning = true
        message = "Backup in progress."
        return Task {
            let outcome = await LibraryBackupEntry.backup(settings: settings)
            isRunning = false
            switch outcome {
            case let .success(note):
                let syncedAt = Date()
                onSuccess(syncedAt)
                (message, error) = ("Backup sync successful at \(formatSyncDate(syncedAt)).\(note)", nil)
            case let .failure(refusal): (message, error) = (nil, refusal.text)
            }
        }
    }
}
