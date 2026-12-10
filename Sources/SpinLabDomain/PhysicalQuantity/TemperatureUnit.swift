import Foundation

/// Typed temperature unit dimension, added 2026-08-08 (PhysicalQuantity registry migration,
/// Phase 3a). Kelvin is canonical, matching every existing temperature consumer
/// (`ThreeOmegaIngestionDomain`, `ThreeOmegaLVMParser`, the Workbench display vocabulary's
/// per-series temperature-value formatter) — none of which currently parses Celsius input.
package enum TemperatureUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case kelvin
    case celsius
}

extension TemperatureUnit {
    /// How a Mapping Profile names the unit; the `UnitBook` gives its meaning.
    package var symbol: String {
        switch self {
        case .kelvin: return "K"
        case .celsius: return "C"
        }
    }
}
