import Foundation
import SpinLabDomain

/// The user's chosen plot display units for the 3ω axes whose units come from the UnitBook.
/// Only non-default choices are stored; a quantity not in `units` shows its default unit.
struct ThreeOmegaDisplayUnitSettings: Sendable, Equatable {
    private(set) var units: [WorkbenchPhysicalQuantity: String] = [:]

    private static let quantityByKey: [String: WorkbenchPhysicalQuantity] = [
        "sigmaXX": .sigmaXX,
        "scalingLawX": .scalingLawX,
        "scalingLawY": .scalingLawY,
        "temperatureDependenceERatio": .temperatureDependenceERatio,
    ]
    private static let keyByQuantity: [WorkbenchPhysicalQuantity: String] = Dictionary(
        uniqueKeysWithValues: quantityByKey.map { ($1, $0) }
    )

    func unit(for quantity: WorkbenchPhysicalQuantity) -> String {
        units[quantity] ?? WorkbenchPlotDisplayVocabulary.defaultDisplayUnit(for: quantity) ?? ""
    }

    /// Persistable form (stable string keys); empty when every axis uses its default.
    func persisted() -> [String: String]? {
        let raw = Dictionary(uniqueKeysWithValues: units.compactMap { quantity, unit in
            Self.keyByQuantity[quantity].map { ($0, unit) }
        })
        return raw.isEmpty ? nil : raw
    }

    /// Replaces the units from persisted text; entries that no longer validate are dropped.
    mutating func restore(_ raw: [String: String]?) {
        units = [:]
        for (key, unit) in raw ?? [:] {
            guard let quantity = Self.quantityByKey[key],
                  let spec = WorkbenchPlotDisplayVocabulary.unitSpec(for: quantity),
                  case .success(let valid) = spec.validate(unit),
                  valid != spec.defaultDisplayUnit else { continue }
            units[quantity] = valid
        }
    }

    /// Validates `candidate` against the UnitBook. Returns whether the unit changed, or the
    /// refusal reason; a refused candidate leaves the previous unit in place.
    mutating func update(_ candidate: String, for quantity: WorkbenchPhysicalQuantity) -> Result<Bool, PlotAxisUnitValidationError> {
        guard let spec = WorkbenchPlotDisplayVocabulary.unitSpec(for: quantity) else { return .success(false) }
        return spec.validate(candidate, expectedUnit: unit(for: quantity)).map { valid in
            guard valid != unit(for: quantity) else { return false }
            units[quantity] = valid == spec.defaultDisplayUnit ? nil : valid
            return true
        }
    }

    /// Converts a Scaling Law fit segment's α and β from their stored SI units into the active
    /// plot display units (`scalingLawY / scalingLawX` for α, `scalingLawY` for β).
    func scalingFitDisplayValues(
        for segment: ThreeOmegaScalingSegment
    ) -> (alphaValue: Double, alphaUnit: String, betaValue: Double, betaUnit: String) {
        let xUnit = unit(for: .scalingLawX)
        let yUnit = unit(for: .scalingLawY)
        let xSpec = WorkbenchPlotDisplayVocabulary.unitSpec(for: .scalingLawX)!
        let ySpec = WorkbenchPlotDisplayVocabulary.unitSpec(for: .scalingLawY)!
        let alphaValue = UnitBook.convertSlope(
            segment.alpha,
            fromX: xSpec.storedUnit,
            fromY: ySpec.storedUnit,
            toX: xUnit,
            toY: yUnit
        ) ?? segment.alpha
        let betaValue = ySpec.convertFromStored(segment.beta, to: yUnit)
        return (
            alphaValue: alphaValue,
            alphaUnit: "(\(yUnit)) / (\(xUnit))",
            betaValue: betaValue,
            betaUnit: yUnit
        )
    }
}
