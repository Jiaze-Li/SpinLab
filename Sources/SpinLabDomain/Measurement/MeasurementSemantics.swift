import Foundation

// MARK: - Task 11 P2a — orthogonal column semantics (design-11-p2 §2.1)
//
// What a *mapped* column means. Parser output never carries these; only a Standardizer that applied
// a Mapping Profile writes them. `PhysicalQuantityID` + `PhysicalQuantityRegistry` stay the single
// quantity/unit authority; this file adds the attributes that are independent of the quantity.

package enum SignalRole: String, Codable, Hashable, Sendable {
    case sweepAxis, longitudinal, transverse, reference, excitation, frequency, auxiliary
}

/// DC, a confirmed lock-in order, "not confirmed" and "does not apply" are four different facts.
package enum HarmonicSpec: Hashable, Sendable {
    case dc
    case order(Int)
    /// The science fact is not confirmed. Never treated as DC.
    case unknown
    /// Harmonics do not apply to this column (temperature, field, angle, frequency).
    case unspecified
}

extension HarmonicSpec: Codable {
    private enum Keys: String, CodingKey { case kind, order }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        let order = try container.decodeIfPresent(Int.self, forKey: .order)
        switch (kind, order) {
        case ("dc", nil): self = .dc
        case ("unknown", nil): self = .unknown
        case ("unspecified", nil): self = .unspecified
        case let ("order", value?) where value >= 1: self = .order(value)
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "invalid harmonic '\(kind)'")
        }
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .dc: try container.encode("dc", forKey: .kind)
        case let .order(value):
            try container.encode("order", forKey: .kind)
            try container.encode(value, forKey: .order)
        case .unknown: try container.encode("unknown", forKey: .kind)
        case .unspecified: try container.encode("unspecified", forKey: .kind)
        }
    }
}

package enum SignalComponent: String, Codable, Hashable, Sendable {
    case x, y, r, theta

    /// The lock-in component that carries the signal of a harmonic: Y for 2ω, X for every other one
    /// (THREE_OMEGA_PHYSICS.md §1). The one place that decides it, for every analysis; the other component is a
    /// phase diagnostic only.
    package static func carrying(harmonic n: Int) -> SignalComponent { n == 2 ? .y : .x }

    /// `3ω`; for 2ω also the component, because a Dataset may hold its X without its Y.
    package static func signalName(harmonic n: Int) -> String { n == 2 ? "2ω Y" : "\(n)ω" }
}

package enum AmplitudeBasis: String, Codable, Hashable, Sendable {
    case rms, peak, dc
}

package enum SignalValueOrigin: String, Codable, Hashable, Sendable {
    case measured, setpoint, instrumentComputed
}

/// Channel slot of a column that is not tied to a PPMS bridge: a common axis, or the signal of a
/// confirmed single-device file.
package let measurementFileChannelID = "file"

package struct MeasurementColumnSemantics: Codable, Hashable, Sendable {
    package var quantity: PhysicalQuantityID
    package var role: SignalRole?
    package var harmonic: HarmonicSpec
    package var component: SignalComponent?
    package var amplitudeBasis: AmplitudeBasis?
    package var valueOrigin: SignalValueOrigin
    package var channelSlot: String

    /// A lock-in phase is an angle, whatever signal it is the phase of.
    package var unitFamily: PhysicalQuantityUnitFamily {
        component == .theta ? .angle : PhysicalQuantityRegistry.entry(for: quantity).unitFamily
    }

    /// Current and voltage amplitudes are meaningless without knowing peak / RMS / DC.
    package var needsAmplitudeBasis: Bool {
        (quantity == .current || quantity == .voltage) && component != .theta
    }

    /// Signals that belong to a measured device (as opposed to a common environment / sweep axis).
    package var isSampleSignal: Bool {
        switch quantity {
        case .rxx, .rxy, .resistance1omega, .resistance3omega, .voltage: return true
        case .current: return role == .longitudinal || role == .transverse || role == .reference
        default: return false
        }
    }

    /// Why this combination is not allowed in a new Mapping or Dataset; `nil` = legal.
    package var violation: String? {
        switch quantity {
        case .resistance1omega, .resistance3omega:
            return "'\(quantity.rawValue)' is a historical identifier; use rxx/rxy with a harmonic"
        case .reciprocalH, .reciprocalK, .reciprocalL, .coerciveField:
            return "'\(quantity.rawValue)' cannot be a mapped measurement column"
        default: break
        }
        if quantity == .rxx, role != .longitudinal { return "rxx requires role 'longitudinal'" }
        if quantity == .rxy, role != .transverse { return "rxy requires role 'transverse'" }
        switch role {
        case .longitudinal, .transverse:
            if !(quantity == .rxx || quantity == .rxy || quantity == .voltage || quantity == .current) {
                return "role '\(role!.rawValue)' needs a resistance, voltage or current"
            }
        case .excitation:
            if !(quantity == .current || quantity == .voltage) { return "role 'excitation' needs a current or voltage" }
        case .frequency:
            if quantity != .frequency { return "role 'frequency' needs quantity 'frequency'" }
        default: break
        }
        let harmonicApplies = quantity == .rxx || quantity == .rxy || quantity == .voltage || quantity == .current
        if harmonicApplies, harmonic == .unspecified {
            return "'\(quantity.rawValue)' needs dc, an order or unknown, not 'unspecified'"
        }
        if !harmonicApplies, harmonic != .unspecified { return "'\(quantity.rawValue)' has no harmonic; use 'unspecified'" }
        if case let .order(value) = harmonic, value < 1 { return "a harmonic order starts at 1" }
        if component != nil {
            if !harmonicApplies { return "'\(quantity.rawValue)' has no lock-in component" }
            if harmonic == .dc { return "a DC value has no lock-in component" }
        }
        if let amplitudeBasis {
            if !needsAmplitudeBasis { return "'\(quantity.rawValue)' has no amplitude basis" }
            if amplitudeBasis == .dc, case .order = harmonic { return "a harmonic amplitude is peak or rms, not dc" }
            if amplitudeBasis != .dc, harmonic == .dc { return "a DC value has amplitude basis 'dc'" }
        }
        if valueOrigin == .setpoint, quantity == .rxx || quantity == .rxy {
            return "a resistance is never a setpoint"
        }
        if channelSlot != measurementFileChannelID, Self.bridgeNumber(channelID: channelSlot) == nil {
            return "channel slot must be 'file' or 'chN'"
        }
        return nil
    }

    /// `ch2` → 2.
    package static func bridgeNumber(channelID: String) -> Int? {
        guard channelID.hasPrefix("ch"), let number = Int(channelID.dropFirst(2)), number >= 1,
              channelID == "ch\(number)" else { return nil }
        return number
    }

    package init(
        quantity: PhysicalQuantityID,
        role: SignalRole? = nil,
        harmonic: HarmonicSpec,
        component: SignalComponent? = nil,
        amplitudeBasis: AmplitudeBasis? = nil,
        valueOrigin: SignalValueOrigin,
        channelSlot: String
    ) {
        self.quantity = quantity
        self.role = role
        self.harmonic = harmonic
        self.component = component
        self.amplitudeBasis = amplitudeBasis
        self.valueOrigin = valueOrigin
        self.channelSlot = channelSlot
    }
}
