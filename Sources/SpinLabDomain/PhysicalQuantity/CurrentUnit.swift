import Foundation

/// Typed current unit dimension, added 2026-08-08 (PhysicalQuantity registry migration,
/// Phase 3a). Milliampere is canonical, matching `config/measuring_condition.json`'s "current"
/// condition (`standardUnit: "mA"`). Microampere is included because that same rule's raw-source
/// matches include "uA" — the only three current units observed anywhere in the codebase.
///
/// Deliberately distinct from `IVCurrentBasis` (Workbench/V3/IVIngestionContracts.swift), which
/// encodes peak-vs-RMS *measurement basis*, not a unit dimension — a peak or RMS reading can be
/// expressed in any of these three units. The two concerns are not merged (2026-08-08 audit §5/§10c).
package enum CurrentUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case ampere
    case milliampere
    case microampere
}

extension CurrentUnit {
    /// How a Mapping Profile names the unit; the `UnitBook` gives its meaning.
    package var symbol: String {
        switch self {
        case .ampere: return "A"
        case .milliampere: return "mA"
        case .microampere: return "uA"
        }
    }
}

package enum CurrentUnitConverter {
    package static func convert(_ value: Double, from: CurrentUnit, to: CurrentUnit) -> Double {
        UnitBook.convert(value, fromSymbol: from.symbol, toSymbol: to.symbol)
    }
}
