import Foundation

/// The RT tabs and their stable persistence keys.
enum RTWorkbenchTab: String, CaseIterable {
    case rtCurve = "R(T)"

    var stableKey: String { "rtCurve" }
}
