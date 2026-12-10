import Foundation
import SpinLabDomain

// MARK: - Task 11 P2a — canonical units of mapped columns; unit texts are read by the `UnitBook`

enum MeasurementUnitCatalog {
    /// `true` when what the file itself declares does not contradict the mapped unit: it is the same
    /// unit in any spelling (`Ohms`, `Ω`, `ohm`). Another prefix (`mOhm` for `ohm`) is a contradiction.
    static func isCompatible(declared: PhysicalQuantityUnitTag, mapped: PhysicalQuantityUnitTag) -> Bool {
        switch declared {
        case .undeclared: return true
        case let .raw(text):
            guard let unit = UnitBook.parse(text) else { return false }
            return unit == mapped.symbol.flatMap(UnitBook.parse)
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
        guard let from = source.symbol.flatMap(UnitBook.parse),
              let to = canonical(for: family(of: source))?.symbol.flatMap(UnitBook.parse) else { return nil }
        return values.map { UnitBook.convert($0, from: from, to: to) ?? .nan }
    }
}
