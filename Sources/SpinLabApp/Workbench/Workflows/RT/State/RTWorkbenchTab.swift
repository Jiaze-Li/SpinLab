import Foundation

/// The RT tabs and their stable persistence keys.
enum RTWorkbenchTab: String, CaseIterable, Identifiable {
    case rtCurve = "R(T)"

    var id: String { rawValue }

    var stableKey: String { "rtCurve" }

    var displayName: String { rawValue }
}
