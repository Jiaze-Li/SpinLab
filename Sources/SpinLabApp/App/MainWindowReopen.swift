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

    /// Reopen unless a visible window already belongs to the main scene. Rules and
    /// Recompute Preview windows alone do not count as "the main window is showing".
    /// - Parameter visibleWindowIdentifiers: `NSWindow.identifier` raw values of the
    ///   windows that are currently visible (nil identifiers as empty strings).
    static func shouldOpenMainWindow(visibleWindowIdentifiers: [String]) -> Bool {
        !visibleWindowIdentifiers.contains { $0.contains(mainWindowID) }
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
    func reopenIfNeeded(visibleWindowIdentifiers: [String]) -> Bool {
        guard MainWindowReopenPolicy.shouldOpenMainWindow(visibleWindowIdentifiers: visibleWindowIdentifiers),
              let open else { return false }
        open()
        return true
    }
}

final class SpinLabAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let identifiers = sender.windows.filter(\.isVisible).map { $0.identifier?.rawValue ?? "" }
        // Handled here: returning false stops AppKit from also applying its default.
        return !MainWindowReopener.shared.reopenIfNeeded(visibleWindowIdentifiers: identifiers)
    }
}
