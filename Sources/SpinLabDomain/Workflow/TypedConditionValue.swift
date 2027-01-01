import Foundation

/// A typed condition value delivered to workflows so they never parse Condition text (#407).
package enum TypedConditionValue: Codable, Hashable, Sendable {
    case text(String)
    case quantity(Double, unit: String)

    package var numericValue: Double? {
        switch self {
        case .text: return nil
        case let .quantity(value, _): return value
        }
    }

    package var unit: String? {
        switch self {
        case .text: return nil
        case let .quantity(_, unit): return unit
        }
    }

    package var textValue: String? {
        switch self {
        case let .text(text): return text
        case .quantity: return nil
        }
    }

    /// Exact unrounded display text for storage/UI summaries.
    package var displayText: String {
        switch self {
        case let .text(text):
            return text
        case let .quantity(value, unit):
            let formatted = Self.formatExact(value)
            return unit.isEmpty ? formatted : "\(formatted) \(unit)"
        }
    }

    private static func formatExact(_ value: Double) -> String {
        if value.isFinite, value == value.rounded(.towardZero), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }
}

/// Shared accessor for reading typed condition values from either pre-typed entries or legacy
/// string condition maps using `UnitBook` (#407). Workflows use this instead of parsing text.
package enum TypedConditionAccessor {
    package static func temperatureK(
        typed: [String: TypedConditionValue] = [:],
        conditions: [String: String]
    ) -> Double? {
        if let q = typed[BuiltInConditionID.temperature]?.numericValue,
           let u = typed[BuiltInConditionID.temperature]?.unit {
            return convert(q, fromUnit: u, toUnit: "K")
        }
        guard let raw = conditions[BuiltInConditionID.temperature] ?? conditions["Temperature"] else {
            return nil
        }
        return parseQuantity(raw, targetUnit: "K")
    }

    package static func fieldT(
        typed: [String: TypedConditionValue] = [:],
        conditions: [String: String]
    ) -> Double? {
        if let q = typed[BuiltInConditionID.field]?.numericValue,
           let u = typed[BuiltInConditionID.field]?.unit {
            return convert(q, fromUnit: u, toUnit: "T")
        }
        guard let raw = conditions[BuiltInConditionID.field] ?? conditions["Field"] else {
            return nil
        }
        return parseQuantity(raw, targetUnit: "T")
    }

    package static func phiOffsetDeg(
        typed: [String: TypedConditionValue] = [:],
        conditions: [String: String]
    ) -> Double? {
        if let q = typed[BuiltInConditionID.phiOffset]?.numericValue {
            if let u = typed[BuiltInConditionID.phiOffset]?.unit, u != "deg", u != "°" {
                return convert(q, fromUnit: u, toUnit: "deg") ?? q
            }
            return q
        }
        if let q = typed["shift"]?.numericValue {
            return q
        }
        guard let raw = conditions[BuiltInConditionID.phiOffset] ?? conditions["shift"] else {
            return nil
        }
        return parseQuantityOrSuffix(raw, allowedSuffixes: ["shift", "deg", "°"], targetUnit: "deg")
    }

    package static func deviceName(
        typed: [String: TypedConditionValue] = [:],
        conditions: [String: String]
    ) -> String? {
        if let text = typed[BuiltInConditionID.device]?.textValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return text
        }
        let raw = (conditions[BuiltInConditionID.device] ?? conditions["Device"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    /// Converts a condition string map (from a file selection or Dataset) into typed values (#407).
    package static func typedConditions(from conditions: [String: String]) -> [String: TypedConditionValue] {
        var result: [String: TypedConditionValue] = [:]
        if let tempK = temperatureK(conditions: conditions) {
            result[BuiltInConditionID.temperature] = .quantity(tempK, unit: "K")
        }
        if let fieldT = fieldT(conditions: conditions) {
            result[BuiltInConditionID.field] = .quantity(fieldT, unit: "T")
        }
        if let phiDeg = phiOffsetDeg(conditions: conditions) {
            result[BuiltInConditionID.phiOffset] = .quantity(phiDeg, unit: "deg")
        }
        if let device = deviceName(conditions: conditions) {
            result[BuiltInConditionID.device] = .text(device)
        }
        return result
    }

    /// Splits a numeric+unit string (e.g. `"300K"`, `"50.004 K"`, `"25000 Oe"`, `"0.5T"`) and converts
    /// to `targetUnit` via `UnitBook`. Plain numbers without a unit are assumed to already be in `targetUnit`.
    package static func parseQuantity(_ raw: String, targetUnit: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let plain = Double(trimmed), plain.isFinite {
            return plain
        }
        guard let (value, suffix) = splitNumberAndSuffix(trimmed) else { return nil }
        return convert(value, fromUnit: suffix, toUnit: targetUnit)
    }

    package static func parseQuantityOrSuffix(
        _ raw: String,
        allowedSuffixes: [String],
        targetUnit: String
    ) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let plain = Double(trimmed), plain.isFinite {
            return plain
        }
        guard let (value, suffix) = splitNumberAndSuffix(trimmed) else { return nil }
        if allowedSuffixes.contains(where: { $0.caseInsensitiveCompare(suffix) == .orderedSame }) {
            return value
        }
        return convert(value, fromUnit: suffix, toUnit: targetUnit)
    }

    package static func splitNumberAndSuffix(_ raw: String) -> (Double, String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"^[+-]?\d+(?:\.\d+)?"#, options: .regularExpression),
              let number = Double(trimmed[range]), number.isFinite else {
            return nil
        }
        let suffix = trimmed[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !suffix.isEmpty else { return nil }
        return (number, suffix)
    }

    private static func convert(_ value: Double, fromUnit: String, toUnit: String) -> Double? {
        guard let source = UnitBook.parseAfterNumber(fromUnit),
              let target = UnitBook.parseAfterNumber(toUnit) else {
            return nil
        }
        return UnitBook.convert(value, from: source, to: target)
    }
}
