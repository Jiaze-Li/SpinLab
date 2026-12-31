import Foundation

/// Identifies which typed unit-family type (if any) governs a `PhysicalQuantityID`. This is
/// identity metadata only — it never carries a unit *value*; two quantities sharing a family
/// (e.g. `.externalMagneticField` and `.coerciveField` both `.magneticField`) remain distinct
/// `PhysicalQuantityID` cases (2026-08-08 audit §5: quantity identity != unit identity).
package enum PhysicalQuantityUnitFamily: Hashable, Sendable {
    case magneticField
    case temperature
    case current
    case resistance
    case voltage
    case angle
    case frequency
    /// No typed unit family exists for this quantity (reciprocal-space coordinates).
    /// Not a placeholder for a future generic type.
    case untyped
}

/// Minimum shared metadata for Tier-A quantities: identity and unit-family membership.
/// Deliberately does NOT own symbols, axis labels, manifest labels, math markup, or any other
/// context-dependent display wording — that remains the Workbench display vocabulary's
/// responsibility (2026-08-08 audit §6). Consumers needing formatted display text still go
/// through that layer; this registry is for Sidecar/MeasurementData/Workflow code that needs
/// quantity/unit identity without a Workbench display dependency.
package enum PhysicalQuantityRegistry {
    package static func unitFamily(for id: PhysicalQuantityID) -> PhysicalQuantityUnitFamily {
        switch id {
        case .externalMagneticField, .coerciveField: return .magneticField
        case .temperature: return .temperature
        case .current: return .current
        case .deviceAngle, .rotatorAngle, .angleOffset: return .angle
        case .voltage: return .voltage
        case .resistance1omega, .resistance3omega, .rxx, .rxy: return .resistance
        case .frequency: return .frequency
        case .reciprocalH, .reciprocalK, .reciprocalL: return .untyped
        }
    }

    /// Canonical internal unit for each typed unit family, expressed via that family's own typed
    /// enum (never a free-text string). `nil` for `.untyped` quantities.
    package static let canonicalMagneticFieldUnit: MagneticFieldUnit = .tesla
    package static let canonicalTemperatureUnit: TemperatureUnit = .kelvin
    package static let canonicalCurrentUnit: CurrentUnit = .milliampere
    package static let canonicalResistanceUnit: ResistanceUnit = .ohm
    package static let canonicalVoltageUnit: VoltageUnit = .volt
    package static let canonicalAngleUnit: AngleUnit = .degree
    package static let canonicalFrequencyUnit: FrequencyUnit = .hertz
}
