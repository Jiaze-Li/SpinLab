import Foundation

/// Shared magnetic-field unit dimension. `externalMagneticField` and `coerciveField` are distinct
/// physical-quantity identities (see `PhysicalQuantityID`) but both measure in this unit
/// dimension, so the conversion logic is centralized here rather than duplicated per quantity.
///
/// Moved from Workbench/Modules/PlotSystem/Display/ to Domain/PhysicalQuantity/ (2026-08-08
/// registry migration, Phase 3a) so Sidecar, MeasurementData, and Workflow can share it without
/// depending on the Workbench display layer. Behavior is unchanged; only the location and the
/// `Codable` conformance (via `String` rawValue, needed for future persistence) are new.
package enum MagneticFieldUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case oersted
    case tesla
    case millitesla
}

extension MagneticFieldUnit {
    /// How a Mapping Profile names the unit; the `UnitBook` gives its meaning.
    package var symbol: String {
        switch self {
        case .oersted: return "Oe"
        case .tesla: return "T"
        case .millitesla: return "mT"
        }
    }
}

package enum WorkbenchMagneticFieldUnitConverter {
    package static func convert(_ value: Double, from: MagneticFieldUnit, to: MagneticFieldUnit) -> Double {
        UnitBook.convert(value, fromSymbol: from.symbol, toSymbol: to.symbol)
    }
}

/// Chooses a magnetic-field display unit (mT vs T) from the magnitude of the values being
/// displayed, so small fields (e.g. coercive fields) read in mT and large fields (e.g. sweep
/// ranges) read in T. `externalMagneticField` and `coerciveField` share this same selector —
/// they remain distinct quantity identities; only the unit-selection mechanics are shared. The
/// unit this returns must drive both the numeric conversion and the label — never infer a unit
/// from label text.
package enum WorkbenchMagneticFieldDisplayPolicy {
    /// - Parameter canonicalTeslaValues: values already converted to Tesla.
    /// - Returns: `.millitesla` if the max absolute magnitude is below 1.0 T, else `.tesla`.
    ///   Defaults to `.tesla` when `values` is empty — there is no magnitude to measure yet
    ///   (e.g. a manifest skeleton built before any field-sweep data is ingested).
    package static func preferredUnit(canonicalTeslaValues values: [Double]) -> MagneticFieldUnit {
        guard let maxAbs = values.map(abs).max() else { return .tesla }
        return maxAbs < 1.0 ? .millitesla : .tesla
    }

    /// Converts `values` from `sourceUnit` to Tesla for magnitude comparison, then selects a
    /// display unit. Does not convert `values` itself — callers convert to the returned unit
    /// separately via `WorkbenchMagneticFieldUnitConverter`.
    package static func preferredUnit(values: [Double], sourceUnit: MagneticFieldUnit) -> MagneticFieldUnit {
        preferredUnit(canonicalTeslaValues: values.map {
            WorkbenchMagneticFieldUnitConverter.convert($0, from: sourceUnit, to: .tesla)
        })
    }
}
