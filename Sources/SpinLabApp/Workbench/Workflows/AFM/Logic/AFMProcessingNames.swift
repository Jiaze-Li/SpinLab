import Foundation

// Names of the processing settings, shared by the Plot controls and the run trace.

extension AFMSurfaceLevel {
    var menuTitle: String {
        switch self {
        case .off: return "Off"
        case .plane: return "Plane"
        case .robustPlane: return "Robust"
        }
    }

    /// Complete name behind the short menu title (tooltip and accessibility value, VC-8).
    var fullName: String {
        switch self {
        case .off: return "Off"
        case .plane: return "Plane Leveling"
        case .robustPlane: return "Robust Plane Leveling"
        }
    }
}

extension AFMLineFlattenOrder {
    var menuTitle: String { polynomialDegree.map(String.init) ?? "Off" }
}

extension AFMZeroReference {
    var menuTitle: String {
        switch self {
        case .none: return "None"
        case .mean: return "Mean"
        case .minimum: return "Minimum"
        }
    }
}
