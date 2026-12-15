import Foundation
import SpinLabDomain

enum WorkbenchDisplayContext: Hashable, Sendable {
    case plotAxis
    case manifestPlainText
    case uiText
}

enum WorkbenchPhysicalQuantity: Hashable, Sendable, CaseIterable {
    case externalMagneticField
    case coerciveField
    case temperature
    case deviceAngle
    case angleOffset
    case resistance1omega
    case resistance3omega
    case rahe1omega
    case rahe3omega
    case raheCombined
    case rxx
    case rxy
    case hallResistance
    case sigmaXX
    case scalingLawX
    case scalingLawY
    case temperatureDependenceERatio
    case current
    case voltage
    case reciprocalH
    case reciprocalK
    case reciprocalL
    case diffractionIntensity
}

enum WorkbenchCurrentBasis: Hashable, Sendable {
    case peak
    case rms
}

enum PlotAxisUnitValidationError: Error, Equatable, Sendable {
    case unreadable(String)
    case dimensionMismatch(input: String, expectedUnit: String)

    var message: String {
        switch self {
        case .unreadable(let input):
            return "UnitBook cannot read \"\(input)\"."
        case .dimensionMismatch(let input, let expectedUnit):
            return "Dimension mismatch: \"\(input)\" cannot convert to \(expectedUnit)."
        }
    }
}

struct PlotAxisUnitSpec: Hashable, Sendable {
    let storedUnit: String
    let defaultDisplayUnit: String

    /// Accepts any unit with the stored unit's dimension: values are always converted from
    /// `storedUnit` into the accepted unit (`convertFromStored`), so label and values agree.
    /// An empty candidate is the deliberate "reset to default" gesture, not an unreadable unit.
    func validate(_ candidate: String, expectedUnit: String? = nil) -> Result<String, PlotAxisUnitValidationError> {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .success(defaultDisplayUnit)
        }
        guard let parsed = UnitBook.parse(trimmed) else {
            return .failure(.unreadable(trimmed))
        }
        guard let stored = UnitBook.parse(storedUnit),
              parsed.dimension == stored.dimension else {
            return .failure(.dimensionMismatch(input: trimmed, expectedUnit: expectedUnit ?? defaultDisplayUnit))
        }
        return .success(trimmed)
    }

    func convertFromStored(_ value: Double, to displayUnit: String) -> Double {
        UnitBook.convert(value, fromSymbol: storedUnit, toSymbol: displayUnit)
    }
}

enum WorkbenchPlotDisplayVocabulary {
    static let axisUnitSpecs: [WorkbenchPhysicalQuantity: PlotAxisUnitSpec] = [
        .externalMagneticField: PlotAxisUnitSpec(
            storedUnit: "T",
            defaultDisplayUnit: "T"
        ),
        .coerciveField: PlotAxisUnitSpec(
            storedUnit: "T",
            defaultDisplayUnit: "Oe"
        ),
        .temperature: PlotAxisUnitSpec(
            storedUnit: "K",
            defaultDisplayUnit: "K"
        ),
        .deviceAngle: PlotAxisUnitSpec(
            storedUnit: "deg",
            defaultDisplayUnit: "deg"
        ),
        .angleOffset: PlotAxisUnitSpec(
            storedUnit: "deg",
            defaultDisplayUnit: "deg"
        ),
        .resistance1omega: PlotAxisUnitSpec(
            storedUnit: "Ω",
            defaultDisplayUnit: "Ω"
        ),
        .resistance3omega: PlotAxisUnitSpec(
            storedUnit: "Ω",
            defaultDisplayUnit: "Ω"
        ),
        .rahe1omega: PlotAxisUnitSpec(
            storedUnit: "Ω",
            defaultDisplayUnit: "Ω"
        ),
        .rahe3omega: PlotAxisUnitSpec(
            storedUnit: "Ω",
            defaultDisplayUnit: "Ω"
        ),
        .raheCombined: PlotAxisUnitSpec(
            storedUnit: "Ω",
            defaultDisplayUnit: "Ω"
        ),
        .rxx: PlotAxisUnitSpec(
            storedUnit: "Ω",
            defaultDisplayUnit: "Ω"
        ),
        .rxy: PlotAxisUnitSpec(
            storedUnit: "Ω",
            defaultDisplayUnit: "Ω"
        ),
        .hallResistance: PlotAxisUnitSpec(
            storedUnit: "Ω",
            defaultDisplayUnit: "Ω"
        ),
        .sigmaXX: PlotAxisUnitSpec(
            storedUnit: "S/m",
            defaultDisplayUnit: "kS/cm"
        ),
        .scalingLawX: PlotAxisUnitSpec(
            storedUnit: "S²/m²",
            defaultDisplayUnit: "kS²/cm²"
        ),
        .scalingLawY: PlotAxisUnitSpec(
            storedUnit: "Ω·m³/V²",
            defaultDisplayUnit: "mΩ·μm³/V²"
        ),
        .temperatureDependenceERatio: PlotAxisUnitSpec(
            storedUnit: "m²/V²",
            defaultDisplayUnit: "μm²/V²"
        ),
        .current: PlotAxisUnitSpec(
            storedUnit: "A",
            defaultDisplayUnit: "mA"
        ),
        .voltage: PlotAxisUnitSpec(
            storedUnit: "V",
            defaultDisplayUnit: "V"
        ),
    ]

    static func unitSpec(for quantity: WorkbenchPhysicalQuantity) -> PlotAxisUnitSpec? {
        axisUnitSpecs[quantity]
    }

    static func defaultDisplayUnit(for quantity: WorkbenchPhysicalQuantity) -> String? {
        axisUnitSpecs[quantity]?.defaultDisplayUnit
    }

    static func label(
        for quantity: WorkbenchPhysicalQuantity,
        context: WorkbenchDisplayContext,
        currentBasis: WorkbenchCurrentBasis? = nil,
        displayUnit: String? = nil,
        signalHarmonic: Int = 3
    ) -> String {
        switch quantity {
        case .externalMagneticField:
            let unit = resolvedDisplayUnit(for: .externalMagneticField, override: displayUnit)
            // Future target label: "μ₀H (T/mT)"
            return "H (\(unit))"
        case .coerciveField:
            let unit = resolvedDisplayUnit(for: .coerciveField, override: displayUnit)
            // Future target label: "μ₀Hc (T/mT)"
            switch context {
            case .plotAxis:
                return #"math:H_{c} (\#(unit))"#
            case .manifestPlainText, .uiText:
                return "Hc (\(unit))"
            }
        case .temperature:
            let unit = resolvedDisplayUnit(for: .temperature, override: displayUnit)
            return "Temperature (\(unit))"
        case .deviceAngle:
            let unit = resolvedDisplayUnit(for: .deviceAngle, override: displayUnit)
            return "Ψ (\(unit))"
        case .angleOffset:
            let unit = resolvedDisplayUnit(for: .angleOffset, override: displayUnit)
            // Future target label: "Angle offset (deg)"
            return "φ (\(unit))"
        case .resistance1omega:
            let unit = resolvedDisplayUnit(for: .resistance1omega, override: displayUnit)
            switch context {
            case .plotAxis:
                return #"math:R^{1ω} (\#(unit))"#
            case .manifestPlainText, .uiText:
                return "R(1ω) (\(unit))"
            }
        case .resistance3omega:
            let unit = resolvedDisplayUnit(for: .resistance3omega, override: displayUnit)
            switch context {
            case .plotAxis:
                return #"math:R^{\#(signalHarmonic)ω} (\#(unit))"#
            case .manifestPlainText, .uiText:
                return "R(\(signalHarmonic)ω) (\(unit))"
            }
        case .rahe1omega:
            let unit = resolvedDisplayUnit(for: .rahe1omega, override: displayUnit)
            switch context {
            case .plotAxis:
                return #"math:R_{AHE}^{1ω} (\#(unit))"#
            case .manifestPlainText, .uiText:
                return "RAHE(1ω) (\(unit))"
            }
        case .rahe3omega:
            let unit = resolvedDisplayUnit(for: .rahe3omega, override: displayUnit)
            switch context {
            case .plotAxis:
                return #"math:R_{AHE}^{\#(signalHarmonic)ω} (\#(unit))"#
            case .manifestPlainText, .uiText:
                return "RAHE(\(signalHarmonic)ω) (\(unit))"
            }
        case .raheCombined:
            let unit = resolvedDisplayUnit(for: .raheCombined, override: displayUnit)
            // AHE's harmonic-agnostic combined R_AHE (post ordinary-Hall background
            // correction) — same quantity family as rahe1omega/rahe3omega, distinct case
            // because AHE has no harmonic to tag. See AHE_LABEL_KEY_AUDIT (docs/HISTORY.md).
            switch context {
            case .plotAxis:
                return #"math:R_{AHE} (\#(unit))"#
            case .manifestPlainText, .uiText:
                return "RAHE (\(unit))"
            }
        case .rxx:
            let unit = resolvedDisplayUnit(for: .rxx, override: displayUnit)
            switch context {
            case .plotAxis:
                return #"math:R_{xx} (\#(unit))"#
            case .manifestPlainText, .uiText:
                return "Rxx (\(unit))"
            }
        case .rxy:
            let unit = resolvedDisplayUnit(for: .rxy, override: displayUnit)
            switch context {
            case .plotAxis:
                return #"math:R_{xy} (\#(unit))"#
            case .manifestPlainText, .uiText:
                return "Rxy (\(unit))"
            }
        case .hallResistance:
            let unit = resolvedDisplayUnit(for: .hallResistance, override: displayUnit)
            switch context {
            case .plotAxis:
                return #"math:R_{H} (\#(unit))"#
            case .manifestPlainText, .uiText:
                return "R_H (\(unit))"
            }
        case .sigmaXX:
            let unit = resolvedDisplayUnit(for: .sigmaXX, override: displayUnit)
            return #"math:σ_{xx} (\#(formatUnitForMathMarkup(unit)))"#
        case .scalingLawX:
            let unit = resolvedDisplayUnit(for: .scalingLawX, override: displayUnit)
            return #"math:σ_{xx}^{2} (\#(formatUnitForMathMarkup(unit)))"#
        case .scalingLawY:
            let unit = resolvedDisplayUnit(for: .scalingLawY, override: displayUnit)
            return #"math:E_{AHE}^{3ω} / (E_{xx}^{3}·σ_{xx}) (\#(formatUnitForMathMarkup(unit)))"#
        case .temperatureDependenceERatio:
            let unit = resolvedDisplayUnit(for: .temperatureDependenceERatio, override: displayUnit)
            return #"math:E_{AHE}^{3ω} / E_{xx}^{3} (\#(formatUnitForMathMarkup(unit)))"#
        case .current:
            let unit = resolvedDisplayUnit(for: .current, override: displayUnit)
            switch currentBasis ?? .peak {
            case .peak:
                return "Current (\(unit), peak)"
            case .rms:
                return "Current (\(unit), RMS)"
            }
        case .voltage:
            let unit = resolvedDisplayUnit(for: .voltage, override: displayUnit)
            return "V (\(unit))"
        case .reciprocalH:
            return "H (r.l.u.)"
        case .reciprocalK:
            return "K (r.l.u.)"
        case .reciprocalL:
            return "L (r.l.u.)"
        case .diffractionIntensity:
            return "Intensity (counts)"
        }
    }

    /// Label for text actually drawn on a rendered chart axis. Fixed to `.plotAxis` so
    /// callers never choose the wrong context — math-markup quantities (e.g. `.rxx`) come
    /// back with the `"math:"` prefix the chart renderer needs to draw subscripts.
    static func plotLabel(
        for quantity: WorkbenchPhysicalQuantity,
        currentBasis: WorkbenchCurrentBasis? = nil,
        displayUnit: String? = nil,
        signalHarmonic: Int = 3
    ) -> String {
        label(for: quantity, context: .plotAxis, currentBasis: currentBasis, displayUnit: displayUnit, signalHarmonic: signalHarmonic)
    }

    private static func resolvedDisplayUnit(for quantity: WorkbenchPhysicalQuantity, override: String?) -> String {
        let trimmed = override?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        return defaultDisplayUnit(for: quantity) ?? ""
    }

    /// Converts `^n` / `^-n` exponents into `^{n}` / `^{-n}` so `MathMarkupRenderer`
    /// renders multi-character exponents (such as `^-2`) as a single superscript group.
    private static func formatUnitForMathMarkup(_ unit: String) -> String {
        unit.replacingOccurrences(
            of: #"\^(-?\d+)"#,
            with: #"^{$1}"#,
            options: .regularExpression
        )
    }

    /// Label for manifest/run-trace/log/UI text — anything that is not drawn on a chart.
    /// Fixed to `.manifestPlainText` so persisted and logged text never picks up `"math:"`
    /// markup meant only for the chart renderer.
    static func plainTextLabel(
        for quantity: WorkbenchPhysicalQuantity,
        currentBasis: WorkbenchCurrentBasis? = nil,
        displayUnit: String? = nil,
        signalHarmonic: Int = 3
    ) -> String {
        label(for: quantity, context: .manifestPlainText, currentBasis: currentBasis, displayUnit: displayUnit, signalHarmonic: signalHarmonic)
    }

    /// `plotLabel(for:)` variant for the magnetic-field-unit-aware quantities.
    static func plotLabel(for quantity: WorkbenchPhysicalQuantity, unit: MagneticFieldUnit) -> String {
        magneticFieldLabel(for: quantity, context: .plotAxis, unit: unit)
    }

    /// `plainTextLabel(for:)` variant for the magnetic-field-unit-aware quantities.
    static func plainTextLabel(for quantity: WorkbenchPhysicalQuantity, unit: MagneticFieldUnit) -> String {
        magneticFieldLabel(for: quantity, context: .manifestPlainText, unit: unit)
    }

    /// Magnetic-field-unit-aware label for `.externalMagneticField` / `.coerciveField`.
    /// Kept separate from `label(for:context:)` because that function's output for these two
    /// quantities is also consumed by `AHEAxisDetector.displayXField` to feed chart-identity
    /// hashing (`WorkbenchArtifactIdentity`) — AHE's migration to this policy is a separate,
    /// not-yet-scheduled phase (see AHE_LABEL_KEY_AUDIT (docs/HISTORY.md)).
    static func magneticFieldLabel(
        for quantity: WorkbenchPhysicalQuantity,
        context: WorkbenchDisplayContext,
        unit: MagneticFieldUnit
    ) -> String {
        let symbol: String
        switch quantity {
        case .externalMagneticField:
            symbol = "μ₀H"
        case .coerciveField:
            symbol = "μ₀Hc"
        default:
            return label(for: quantity, context: context)
        }
        let unitText: String
        switch unit {
        case .oersted: unitText = "Oe"
        case .tesla: unitText = "T"
        case .millitesla: unitText = "mT"
        }
        return "\(symbol) (\(unitText))"
    }

    /// Formats a single temperature value (Kelvin) as a compact per-series legend label,
    /// e.g. "300 K" or "77.5 K". Distinct from `label(for: .temperature, ...)`, which
    /// produces the axis-level quantity+unit string ("Temperature (K)"), not a value.
    static func temperatureValueLabel(_ kelvin: Double) -> String {
        kelvin.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(kelvin)) K"
            : String(format: "%.1f K", kelvin)
    }
}
