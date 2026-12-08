import Foundation
import SpinLabDomain

// MARK: - Task 11 P2a — unit symbols a Mapping Profile may name, canonical units and conversion

enum MeasurementUnitCatalog {
    /// Exact, case-sensitive symbols accepted as `sourceUnit` in `measurement_mappings.json`.
    static let symbols: [String: PhysicalQuantityUnitTag] = [
        "K": .temperature(.kelvin), "C": .temperature(.celsius),
        "T": .magneticField(.tesla), "mT": .magneticField(.millitesla), "Oe": .magneticField(.oersted),
        "A": .current(.ampere), "mA": .current(.milliampere), "uA": .current(.microampere),
        "ohm": .resistance(.ohm), "kohm": .resistance(.kiloohm), "mohm": .resistance(.milliohm),
        "V": .voltage(.volt), "mV": .voltage(.millivolt), "uV": .voltage(.microvolt), "nV": .voltage(.nanovolt),
        "degree": .angle(.degree), "radian": .angle(.radian),
        "hertz": .frequency(.hertz), "kilohertz": .frequency(.kilohertz)
    ]

    /// Unit text a file may declare itself (loader `.raw`), mapped to the catalog symbol.
    private static let fileSpellings: [String: String] = [
        "Ohm": "ohm", "Ohms": "ohm", "ohm": "ohm", "ohms": "ohm", "Ω": "ohm",
        "kOhm": "kohm", "kOhms": "kohm", "mOhm": "mohm", "mOhms": "mohm",
        "V": "V", "mV": "mV", "uV": "uV", "nV": "nV", "A": "A", "mA": "mA", "uA": "uA", "µA": "uA",
        "deg": "degree", "degree": "degree", "rad": "radian", "Hz": "hertz", "kHz": "kilohertz",
        "K": "K", "C": "C", "T": "T", "mT": "mT", "Oe": "Oe"
    ]

    /// `true` when what the file itself declares does not contradict the mapped unit.
    static func isCompatible(declared: PhysicalQuantityUnitTag, mapped: PhysicalQuantityUnitTag) -> Bool {
        switch declared {
        case .undeclared: return true
        case let .raw(text): return fileSpellings[text].flatMap { symbols[$0] } == mapped
        default: return declared == mapped
        }
    }

    static func family(of tag: PhysicalQuantityUnitTag) -> PhysicalQuantityUnitFamily {
        switch tag {
        case .magneticField: return .magneticField
        case .temperature: return .temperature
        case .current: return .current
        case .resistance: return .resistance
        case .voltage: return .voltage
        case .angle: return .angle
        case .frequency: return .frequency
        case .raw, .undeclared: return .untyped
        }
    }

    static func canonical(for family: PhysicalQuantityUnitFamily) -> PhysicalQuantityUnitTag? {
        switch family {
        case .magneticField: return .magneticField(PhysicalQuantityRegistry.canonicalMagneticFieldUnit)
        case .temperature: return .temperature(PhysicalQuantityRegistry.canonicalTemperatureUnit)
        case .current: return .current(PhysicalQuantityRegistry.canonicalCurrentUnit)
        case .resistance: return .resistance(PhysicalQuantityRegistry.canonicalResistanceUnit)
        case .voltage: return .voltage(PhysicalQuantityRegistry.canonicalVoltageUnit)
        case .angle: return .angle(PhysicalQuantityRegistry.canonicalAngleUnit)
        case .frequency: return .frequency(PhysicalQuantityRegistry.canonicalFrequencyUnit)
        case .untyped: return nil
        }
    }

    /// Converts into the canonical unit of the source unit's family. Non-finite values stay as they are.
    static func canonicalValues(_ values: [Double], from source: PhysicalQuantityUnitTag) -> [Double]? {
        switch source {
        case let .magneticField(unit):
            return values.map { WorkbenchMagneticFieldUnitConverter.convert($0, from: unit, to: PhysicalQuantityRegistry.canonicalMagneticFieldUnit) }
        case let .temperature(unit):
            return values.map { TemperatureUnitConverter.convert($0, from: unit, to: PhysicalQuantityRegistry.canonicalTemperatureUnit) }
        case let .current(unit):
            return values.map { CurrentUnitConverter.convert($0, from: unit, to: PhysicalQuantityRegistry.canonicalCurrentUnit) }
        case let .resistance(unit): return values.map { $0 * unit.toCanonicalFactor }
        case let .voltage(unit): return values.map { $0 * unit.toCanonicalFactor }
        case let .angle(unit): return values.map { $0 * unit.toCanonicalFactor }
        case let .frequency(unit): return values.map { $0 * unit.toCanonicalFactor }
        case .raw, .undeclared: return nil
        }
    }
}
