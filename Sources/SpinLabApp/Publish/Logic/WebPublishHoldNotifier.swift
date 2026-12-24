import Foundation
import SpinLabCore
import UserNotifications

/// Tells the researcher once about a held or stopped web page update, with a macOS notification, never at night.
/// The background run calls it every minute, whether the app is open or closed, so a hold found at night is
/// told in the morning.
struct WebPublishHoldNotifier: Sendable {
    /// Shows one notification; false when it could not be shown, so it stays due.
    var post: @Sendable (_ title: String, _ body: String) async -> Bool = Self.postToNotificationCenter

    /// 22:30 to 07:00 in the researcher's time zone.
    static func isQuiet(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: "Asia/Singapore") else { return false }
        calendar.timeZone = zone
        let time = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        return minutes >= 22 * 60 + 30 || minutes < 7 * 60
    }

    /// Notifies about the waiting hold of this Library, if there is one nobody was told about.
    func notifyIfDue(
        libraryRoot: URL, webRepo: URL, stateStore: WebPublishStateStore, now: Date,
        lockDirectory: URL = LibraryWriteLease.defaultLockDirectory()
    ) async {
        guard Self.isDue(stateStore.load(libraryRoot: libraryRoot, webRepo: webRepo).hold, now: now) else { return }
        // A publish under way may be about to clear or replace the hold; the next minute looks again.
        guard let lock = try? await WebLibraryPublishRun.PublishLock.acquire(in: lockDirectory, timeout: .zero) else { return }
        defer { lock.release() }
        var state = stateStore.load(libraryRoot: libraryRoot, webRepo: webRepo)
        guard let hold = state.hold, Self.isDue(hold, now: now) else { return }
        guard await post(hold.title, hold.summary + " Open Publish in SpinLab.") else { return }
        state.hold?.notifiedAt = now
        do {
            try stateStore.save(state)
        } catch {
            AppLogger.shared.warning(.library, "Web publish record not saved", metadata: ["error": error.localizedDescription])
        }
    }

    private static func isDue(_ hold: WebPublishHold?, now: Date) -> Bool {
        guard let hold else { return false }
        return hold.notifiedAt == nil && now.timeIntervalSince(hold.heldAt) >= hold.notifyAfter && !isQuiet(now)
    }

    /// Asks macOS once for permission to notify; called by the real app window, because only an app on screen can ask.
    static func requestPermission() {
        guard canUseNotificationCenter else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                AppLogger.shared.warning(.system, "Notifications are not available", metadata: ["error": error.localizedDescription])
            }
        }
    }

    /// Only the real app has a notification centre: it aborts in a process without an app bundle, such as a test.
    private static var canUseNotificationCenter: Bool {
        IsolatedLaunch.active == nil && !AppInternalPaths.isRunningTests() && Bundle.main.bundleURL.pathExtension == "app"
    }

    @Sendable private static func postToNotificationCenter(title: String, body: String) async -> Bool {
        guard canUseNotificationCenter else { return false }
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        do {
            try await center.add(UNNotificationRequest(identifier: "web-publish-hold", content: content, trigger: nil))
            return true
        } catch {
            AppLogger.shared.warning(.system, "Notification not shown", metadata: ["error": error.localizedDescription])
            return false
        }
    }
}
