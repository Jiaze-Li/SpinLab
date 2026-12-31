import Foundation
import Observation
import SpinLabCore

/// The run of the Sync Backup button and of the daily backup: at most one at a time, and what the page says about it.
@MainActor @Observable
final class LibraryBackupRun {
    private(set) var isRunning = false
    var message: String?
    var error: String?
    private(set) var confirmation: LibraryBackupEntry.Check?

    /// Starts a backup, unless one is still running. `onSuccess` gets the time it ended. Returns the started run.
    @discardableResult
    func start(
        settings: LibrarySettings, formatSyncDate: @escaping (Date) -> String, onSuccess: @escaping @MainActor (Date) -> Void
    ) -> Task<Void, Never>? {
        guard !isRunning else { return nil }
        error = nil
        confirmation = nil
        if case let .failure(refusal) = LibraryBackupEntry.locations(settings: settings) { error = refusal.text; return nil }
        isRunning = true
        message = "Backup in progress."
        return Task {
            let outcome = await LibraryBackupEntry.backup(settings: settings)
            isRunning = false
            switch outcome {
            case let .success(result):
                let syncedAt = Date()
                if case let .frozen(version) = result {
                    confirmation = .init(root: settings.rootPath, version: version, time: syncedAt)
                } else if case let .unchangedFrozen(version) = result {
                    confirmation = .init(root: settings.rootPath, version: version, time: syncedAt)
                }
                onSuccess(syncedAt)
                switch result {
                case .created: message = "Backup sync successful at \(formatSyncDate(syncedAt))."
                case .unchanged: message = "Library unchanged. No new snapshot."
                case .frozen: message = "Backup frozen locally at \(formatSyncDate(syncedAt))."
                case .unchangedFrozen: message = "Library unchanged. Local freeze verified."
                }
                error = nil
            case let .failure(refusal): (message, error) = (nil, refusal.text)
            }
        }
    }

    /// Backs up by itself on every day the app is open: it looks a minute after launch and then once an hour, and starts
    /// a backup when the last one is not from today. `backUp` may return nil when nothing can be backed up now; the next look asks again. So a backup that keeps failing is tried once an hour at most.
    /// `onOverdue` gets the error, once for each last backup, when tries fail and that one is more than two days old or there is none.
    func keepDaily(
        lastBackup: () -> Date?, backUp: () -> Task<Void, Never>?, onOverdue: (String) -> Void,
        now: () -> Date = Date.init, sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        var wait = Duration.seconds(60), warnedFor: Date? = .distantFuture
        var checked: (snapshot: Date, day: Date)?
        while (try? await sleep(wait)) != nil {
            wait = .seconds(3600)
            let last = lastBackup()
            let today = Calendar.current.startOfDay(for: now())
            if let last, Calendar.current.isDate(last, inSameDayAs: today) { continue }
            if let checked, checked.snapshot == last, checked.day == today, error == nil { continue }
            if let task = backUp() {
                await task.value
                // An unchanged check leaves the newest version's timestamp alone.
                if error == nil, let last { checked = (last, today) }
            }
            if let error, last != warnedFor, last.map({ now().timeIntervalSince($0) > 2 * 86_400 }) ?? true {
                warnedFor = last
                onOverdue(error)
            }
        }
    }
}
