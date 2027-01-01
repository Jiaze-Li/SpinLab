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

    private var locationRevision = 0

    func resetLocation() {
        locationRevision += 1
        confirmation = nil
        message = nil
        error = nil
    }

    /// Starts a backup, unless one is still running. `onSuccess` gets the time it ended. Returns the started run.
    @discardableResult
    func start(
        settings: LibrarySettings, formatSyncDate: @escaping (Date) -> String, onSuccess: @escaping @MainActor (Date) -> Void
    ) -> Task<Void, Never>? {
        guard !isRunning else { return nil }
        error = nil
        confirmation = nil
        if case let .failure(refusal) = LibraryBackupEntry.locations(settings: settings) { error = refusal.text; return nil }
        let revision = locationRevision
        isRunning = true
        message = "Backup in progress."
        return Task {
            let outcome = await LibraryBackupEntry.backup(settings: settings)
            isRunning = false
            guard revision == locationRevision else { return }
            switch outcome {
            case let .success((result, notice)):
                let syncedAt = Date()
                onSuccess(syncedAt)
                switch result {
                case let .copiedWithoutID(receipt):
                    confirmation = .init(root: settings.rootPath, version: receipt.snapshot, time: syncedAt, receipt: receipt)
                    message = "Backup successful. No Library ID. This check lasts until restart."
                case .created: message = "Backup sync successful at \(formatSyncDate(syncedAt))."
                case .unchanged: message = "Library unchanged. No new snapshot."
                case let .frozen(version), let .unchangedFrozen(version):
                    confirmation = .init(root: settings.rootPath, version: version, time: syncedAt)
                    message = result == .frozen(version) ? "Backup frozen locally at \(formatSyncDate(syncedAt))."
                        : "Library unchanged. Local freeze verified."
                }
                message? += notice
                error = nil
            case let .failure(refusal): (message, error) = (nil, refusal.text)
            }
        }
    }

    /// Backs up by itself on every day the app is open: it looks a minute after launch and then once an hour, and starts
    /// a backup when the last one is not from today. `backUp` may return nil when nothing can be backed up now; the next look asks again. So a backup that keeps failing is tried once an hour at most.
    /// `onOverdue` gets the error, once for each last backup, when tries fail and that one is more than two days old or there is none.
    func keepDaily(
        settings: () -> LibrarySettings,
        lastBackup: (() -> Date?)? = nil, backUp: () -> Task<Void, Never>?, onOverdue: (String) -> Void,
        now: () -> Date = Date.init, sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        var wait = Duration.seconds(60), warnedFor: Date? = .distantFuture
        var scope: (String?, String?, String?) = (nil, nil, nil)
        var checked: (snapshot: Date, day: Date)?
        while (try? await sleep(wait)) != nil {
            wait = .seconds(3600)
            let revision = locationRevision
            let current = settings()
            let id = current.rootURL.flatMap { try? LibraryIdentityService.readLibraryId(rootURL: $0) }
            let key = (current.rootPath, current.backupPath, id)
            if scope != key {
                scope = key
                checked = nil
                warnedFor = .distantFuture
            }
            let last: Date?
            if let lastBackup {
                last = lastBackup()
            } else {
                let lookup = await LibraryBackupEntry.lookup(settings: current, confirmed: confirmation)
                guard revision == locationRevision, !isRunning else { continue }
                last = lookup.date
                if !lookup.notice.isEmpty, error == nil { message = lookup.notice }
            }
            let today = Calendar.current.startOfDay(for: now())
            if let last, Calendar.current.isDate(last, inSameDayAs: today) { continue }
            if let checked, checked.snapshot == last, checked.day == today, error == nil { continue }
            if let task = backUp() {
                await task.value
                guard revision == locationRevision else { continue }
                // A new receipt supersedes the pre-run time. An unchanged ordinary copy keeps its old date.
                if error == nil, let verified = confirmation?.time ?? last { checked = (verified, today) }
            }
            if let error, last != warnedFor, last.map({ now().timeIntervalSince($0) > 2 * 86_400 }) ?? true {
                warnedFor = last
                onOverdue(error)
            }
        }
    }
}
