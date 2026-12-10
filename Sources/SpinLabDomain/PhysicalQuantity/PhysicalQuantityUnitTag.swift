import Foundation

/// Per-column unit identity for a `MeasurementColumn`, added 2026-08-08 (Phase 3c,
/// LoadedMeasurement foundation). Wraps the typed, convertible unit families plus two honest
/// fallback states for everything else, so every loaded column can state what unit its values are
/// already in without a loader ever needing to invent a speculative unit.
///
/// `.raw` preserves the literal unit text/symbol exactly as the file declared it (e.g. "Ohm" vs
/// "Ohms" are kept distinct, not normalized) — normalization is a workflow/display decision, not
/// a loading fact. `.undeclared` means the file/format provides no unit information at all (e.g.
/// LVM's headerless positional columns).
///
/// This type is purely descriptive. Nothing on `LoadedMeasurement`/`MeasurementColumn` ever
/// converts values — conversion is workflow-owned, via the `UnitBook` and the typed converters.
package enum PhysicalQuantityUnitTag: Hashable, Sendable {
    case magneticField(MagneticFieldUnit)
    case temperature(TemperatureUnit)
    case current(CurrentUnit)
    case resistance(ResistanceUnit)
    case voltage(VoltageUnit)
    case angle(AngleUnit)
    case frequency(FrequencyUnit)
    case raw(String)
    case undeclared
}

extension PhysicalQuantityUnitTag {
    /// Every typed unit a stored table column may have.
    private static let typed: [PhysicalQuantityUnitTag] =
        MagneticFieldUnit.allCases.map(Self.magneticField) + TemperatureUnit.allCases.map(Self.temperature)
        + CurrentUnit.allCases.map(Self.current) + ResistanceUnit.allCases.map(Self.resistance)
        + VoltageUnit.allCases.map(Self.voltage) + AngleUnit.allCases.map(Self.angle)
        + FrequencyUnit.allCases.map(Self.frequency)

    /// The symbol of a typed unit; `nil` for a raw or undeclared one.
    package var symbol: String? {
        switch self {
        case let .magneticField(unit): return unit.symbol
        case let .temperature(unit): return unit.symbol
        case let .current(unit): return unit.symbol
        case let .resistance(unit): return unit.symbol
        case let .voltage(unit): return unit.symbol
        case let .angle(unit): return unit.symbol
        case let .frequency(unit): return unit.symbol
        case .raw, .undeclared: return nil
        }
    }

    /// The typed unit a unit text means, by any spelling the `UnitBook` reads. `nil` when the book
    /// cannot read it or the table format has no such unit.
    package static func typedUnit(_ text: String) -> PhysicalQuantityUnitTag? {
        guard let unit = UnitBook.parse(text) else { return nil }
        return typed.first { $0.symbol.flatMap(UnitBook.parse) == unit }
    }
}
