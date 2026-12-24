// Test-only shorthands over Library result types. The app branches on the cases and items
// directly, so these summaries live with the tests that use them (unused-code rule 6a: code
// only tests call is not product code).
@testable import SpinLabApp

extension LibrarySampleEmptyCheckResult {
    /// Anything but a provably empty sample needs the user's confirmation before deletion.
    var requiresConfirmation: Bool {
        switch self {
        case .empty:
            return false
        case .nonEmpty, .unreadable:
            return true
        }
    }
}
