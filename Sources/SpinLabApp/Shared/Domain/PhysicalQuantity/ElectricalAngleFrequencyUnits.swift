import Foundation

// Typed unit families for resistance, voltage, angle and frequency (Task 11 P2a). Every
// conversion is a plain factor to the canonical unit. Peak and RMS amplitudes are *not* units:
// they are recorded as column semantics and never converted here.

enum ResistanceUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case ohm
    case kiloohm
    case milliohm

    var toCanonicalFactor: Double {
        switch self {
        case .ohm: return 1
        case .kiloohm: return 1e3
        case .milliohm: return 1e-3
        }
    }
}

enum VoltageUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case volt
    case millivolt
    case microvolt
    case nanovolt

    var toCanonicalFactor: Double {
        switch self {
        case .volt: return 1
        case .millivolt: return 1e-3
        case .microvolt: return 1e-6
        case .nanovolt: return 1e-9
        }
    }
}

enum AngleUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case degree
    case radian

    var toCanonicalFactor: Double {
        switch self {
        case .degree: return 1
        case .radian: return 180 / Double.pi
        }
    }
}

enum FrequencyUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case hertz
    case kilohertz

    var toCanonicalFactor: Double {
        switch self {
        case .hertz: return 1
        case .kilohertz: return 1e3
        }
    }
}
