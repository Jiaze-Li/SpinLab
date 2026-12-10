import Foundation

// Typed unit families for resistance, voltage, angle and frequency (Task 11 P2a). Each case names
// its unit; the `UnitBook` gives its meaning. Peak and RMS amplitudes are *not* units: they are
// recorded as column semantics and never converted here.

package enum ResistanceUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case ohm
    case kiloohm
    case milliohm

    package var symbol: String {
        switch self {
        case .ohm: return "ohm"
        case .kiloohm: return "kohm"
        case .milliohm: return "mohm"
        }
    }
}

package enum VoltageUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case volt
    case millivolt
    case microvolt
    case nanovolt

    package var symbol: String {
        switch self {
        case .volt: return "V"
        case .millivolt: return "mV"
        case .microvolt: return "uV"
        case .nanovolt: return "nV"
        }
    }
}

package enum AngleUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case degree
    case radian

    package var symbol: String { rawValue }
}

package enum FrequencyUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case hertz
    case kilohertz

    package var symbol: String { rawValue }
}
