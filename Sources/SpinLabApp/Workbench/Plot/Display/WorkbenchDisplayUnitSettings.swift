import Foundation
import SpinLabDomain

/// User-chosen plot display units for any convertible `WorkbenchPhysicalQuantity`, backed by the
/// single `UnitBook` path (`WorkbenchPlotDisplayVocabulary.axisUnitSpecs`). Only non-default
/// choices are stored; a quantity not in `units` uses its default (or a caller-supplied dynamic
/// default such as the magnetic-field magnitude policy).
struct WorkbenchDisplayUnitSettings: Sendable, Equatable {
    private(set) var units: [WorkbenchPhysicalQuantity: String] = [:]

    private static let quantityByKey: [String: WorkbenchPhysicalQuantity] = [
        "externalMagneticField": .externalMagneticField,
        "coerciveField": .coerciveField,
        "temperature": .temperature,
        "deviceAngle": .deviceAngle,
        "angleOffset": .angleOffset,
        "resistance1omega": .resistance1omega,
        "resistance3omega": .resistance3omega,
        "rahe1omega": .rahe1omega,
        "rahe3omega": .rahe3omega,
        "raheCombined": .raheCombined,
        "rxx": .rxx,
        "rxy": .rxy,
        "hallResistance": .hallResistance,
        "sigmaXX": .sigmaXX,
        "scalingLawX": .scalingLawX,
        "scalingLawY": .scalingLawY,
        "temperatureDependenceERatio": .temperatureDependenceERatio,
        "current": .current,
        "voltage": .voltage,
    ]
    private static let keyByQuantity: [WorkbenchPhysicalQuantity: String] = Dictionary(
        uniqueKeysWithValues: quantityByKey.map { ($1, $0) }
    )

    /// Active display unit for `quantity`. Uses `defaultOverride` when supplied and no user
    /// override is stored (for example, auto-selected `mT`/`T` for magnetic field or `mV` for IV).
    func unit(for quantity: WorkbenchPhysicalQuantity, defaultOverride: String? = nil) -> String {
        if let chosen = units[quantity] { return chosen }
        if let defaultOverride, !defaultOverride.isEmpty { return defaultOverride }
        return WorkbenchPlotDisplayVocabulary.defaultDisplayUnit(for: quantity) ?? ""
    }

    /// Persistable form (stable string keys); nil when every axis uses its default.
    func persisted() -> [String: String]? {
        let raw = Dictionary(uniqueKeysWithValues: units.compactMap { quantity, unit in
            Self.keyByQuantity[quantity].map { ($0, unit) }
        })
        return raw.isEmpty ? nil : raw
    }

    /// The units persisted text names, as `restore` reads them.
    static func restored(_ raw: [String: String]?) -> [WorkbenchPhysicalQuantity: String] {
        var settings = WorkbenchDisplayUnitSettings()
        settings.restore(raw)
        return settings.units
    }

    /// Replaces the units from persisted text; unknown keys, empty entries and entries that no
    /// longer validate are dropped so legacy packs/snapshots decode safely. An entry equal to a
    /// fixed default is dropped too; a magnetic-field choice is kept, because its default depends
    /// on the data (`PlotAxisUnitSpec.defaultFollowsFieldMagnitude`) and the user chose it.
    mutating func restore(_ raw: [String: String]?) {
        units = [:]
        for (key, unit) in raw ?? [:] {
            guard let quantity = Self.quantityByKey[key],
                  let spec = WorkbenchPlotDisplayVocabulary.unitSpec(for: quantity),
                  !unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .success(let valid) = spec.validate(unit),
                  spec.defaultFollowsFieldMagnitude || valid != spec.defaultDisplayUnit else { continue }
            units[quantity] = valid
        }
    }

    /// Validates `candidate` against the UnitBook. Returns whether the unit changed, or the
    /// refusal reason; a refused candidate leaves the previous unit in place.
    /// An empty candidate clears the override (restoring `defaultOverride` or the spec default).
    mutating func update(
        _ candidate: String,
        for quantity: WorkbenchPhysicalQuantity,
        defaultOverride: String? = nil
    ) -> Result<Bool, PlotAxisUnitValidationError> {
        guard let spec = WorkbenchPlotDisplayVocabulary.unitSpec(for: quantity) else { return .success(false) }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = unit(for: quantity, defaultOverride: defaultOverride)
        if trimmed.isEmpty {
            let changed = units[quantity] != nil
            units[quantity] = nil
            return .success(changed)
        }
        return spec.validate(trimmed, expectedUnit: current).map { valid in
            guard valid != current else { return false }
            let effectiveDefault = (defaultOverride?.isEmpty == false) ? defaultOverride! : spec.defaultDisplayUnit
            units[quantity] = valid == effectiveDefault ? nil : valid
            return true
        }
    }

    /// Converts a series of values from `sourceUnit` (defaults to the spec's `storedUnit`) into the
    /// active display unit for `quantity` using `UnitBook`.
    static func convert(
        _ values: [Double],
        for quantity: WorkbenchPhysicalQuantity,
        from sourceUnit: String? = nil,
        to displayUnit: String? = nil,
        displayUnits: [WorkbenchPhysicalQuantity: String] = [:]
    ) -> [Double] {
        guard let spec = WorkbenchPlotDisplayVocabulary.unitSpec(for: quantity) else { return values }
        let from = sourceUnit ?? spec.storedUnit
        let target = displayUnit ?? displayUnits[quantity] ?? spec.defaultDisplayUnit
        if from == target { return values }
        return values.map { UnitBook.convert($0, fromSymbol: from, toSymbol: target) }
    }
}
