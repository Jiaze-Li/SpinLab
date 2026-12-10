import Foundation

/// Read-time-only normalization of a mapped built-in condition's raw string value into its unit
/// family's canonical unit. Never mutates Sidecar storage — `effectiveConditions` and `ruleSnapshot`
/// are untouched; this only computes a derived numeric view on demand. Custom or unparseable values
/// return `nil`; callers must fall back to the raw string exactly as before. Units are read by the
/// `UnitBook`.
package enum SidecarConditionNormalizer {
    /// Parses `rawValue` as `<number><unit suffix>` (e.g. "300K", "0.5T", "10mA") and converts it
    /// to `quantity`'s canonical unit. Returns `nil` when `quantity` is not a temperature, field or
    /// current, the string doesn't parse as a leading number, or the suffix is not a unit of that
    /// quantity — in every `nil` case the caller's existing raw-string behavior is unaffected.
    package static func normalizedCanonicalValue(quantity: PhysicalQuantityID, rawValue: String) -> Double? {
        guard let (numericValue, unitSuffix) = splitNumericAndUnitSuffix(rawValue),
              let source = UnitBook.parseAfterNumber(unitSuffix) else { return nil }

        let canonical: String
        switch PhysicalQuantityRegistry.entry(for: quantity).unitFamily {
        case .temperature: canonical = PhysicalQuantityRegistry.canonicalTemperatureUnit.symbol
        case .magneticField: canonical = PhysicalQuantityRegistry.canonicalMagneticFieldUnit.symbol
        case .current: canonical = PhysicalQuantityRegistry.canonicalCurrentUnit.symbol
        case .resistance, .voltage, .angle, .frequency, .untyped:
            // No Sidecar condition is normalized for these families.
            return nil
        }
        return UnitBook.parse(canonical).flatMap { UnitBook.convert(numericValue, from: source, to: $0) }
    }

    private static func splitNumericAndUnitSuffix(_ raw: String) -> (value: Double, unitSuffix: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numberRange = trimmed.range(of: #"^-?\d+(\.\d+)?"#, options: .regularExpression) else {
            return nil
        }
        guard let value = Double(trimmed[numberRange]) else { return nil }
        let unitSuffix = trimmed[numberRange.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !unitSuffix.isEmpty else { return nil }
        return (value, unitSuffix)
    }
}

extension SpinLabFileSidecar {
    /// Convenience: normalizes this sidecar's effective condition value for `quantity` (via its
    /// mapped condition ID) into the quantity's canonical unit. `nil` under the same conditions as
    /// `SidecarConditionNormalizer.normalizedCanonicalValue` — including when the quantity has no
    /// built-in condition mapping or the condition is absent.
    package func normalizedConditionValue(for quantity: PhysicalQuantityID) -> Double? {
        guard let rawValue = conditionValue(for: quantity) else { return nil }
        return SidecarConditionNormalizer.normalizedCanonicalValue(quantity: quantity, rawValue: rawValue)
    }
}
