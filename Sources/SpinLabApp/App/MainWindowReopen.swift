import AppKit
import SwiftUI

/// Decides whether a Dock-icon reopen must bring the main window back.
///
/// SwiftUI does not re-create the main `WindowGroup` window on its own after the user
/// closes it with the red button (#426), so the app handles the standard macOS reopen
/// event itself. The rule is pure so it is testable without a GUI.
enum MainWindowReopenPolicy {
    /// Identifier of the main `WindowGroup` scene (also used by `openWindow`).
    static let mainWindowID = "spin-main"

    /// Open a new main window only when no main-scene window exists at all. A main
    /// window that is minimized or hidden still exists, so AppKit's default reopen
    /// restores it and we must not create a second one. Rules and Recompute Preview
    /// windows do not count as "the main window exists".
    /// - Parameter existingWindowIdentifiers: `NSWindow.identifier` raw values of every
    ///   window the app still owns, visible or not (nil identifiers as empty strings).
    static func shouldOpenMainWindow(existingWindowIdentifiers: [String]) -> Bool {
        !existingWindowIdentifiers.contains { $0.contains(mainWindowID) }
    }
}

/// Holds the SwiftUI `openWindow` action captured from the main scene so AppKit-level
/// callbacks (Dock reopen) can reopen the main window. Window state lives in the
/// app-level `SpinLabAppState`, so the reopened window shows the current state.
@MainActor
final class MainWindowReopener {
    static let shared = MainWindowReopener()
    private var open: (() -> Void)?

    func install(_ openMain: @escaping () -> Void) { open = openMain }

    /// Returns true when it opened the main window.
    @discardableResult
    func reopenIfNeeded(existingWindowIdentifiers: [String]) -> Bool {
        guard MainWindowReopenPolicy.shouldOpenMainWindow(existingWindowIdentifiers: existingWindowIdentifiers),
              let open else { return false }
        open()
        return true
    }
}

@MainActor
final class SpinLabAppDelegate: NSObject, NSApplicationDelegate {
    let updates = UpdateRestart()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        updates.shouldTerminate(sender)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // All windows, not only visible ones: a minimized main window must be restored by
        // AppKit's default (return true), not duplicated.
        let identifiers = sender.windows.map { $0.identifier?.rawValue ?? "" }
        // When we open the window ourselves, return false so AppKit does not also act.
        return !MainWindowReopener.shared.reopenIfNeeded(existingWindowIdentifiers: identifiers)
    }
}
