import Foundation
import SpinLabDomain

/// Turns a matched condition token into the condition's standard unit and precision.
enum ConditionValueStandardization {
    /// A condition rule's unit converted into the standard unit by the `UnitBook`. `nil` when the
    /// book cannot read one of them or they measure different things (`shift`); the rule's
    /// hand-written transform applies then.
    static func convertUnit(_ value: Double, from ruleUnit: String, to standardUnit: String) -> Double? {
        guard let from = UnitBook.parseAfterNumber(ruleUnit),
              let to = UnitBook.parseAfterNumber(standardUnit) else { return nil }
        return UnitBook.convert(value, from: from, to: to)
    }

    static func apply(
        matched: String,
        ruleUnit: String,
        transform: String?,
        standardization: FilenameRuleSet.ConditionStandardization?,
        ruleID: String,
        ruleIndex: Int,
        warnings: inout [String]
    ) -> String {
        guard let standardization, let standardUnit = standardization.standardUnit else {
            return matched
        }
        guard let split = splitNumericUnitToken(matched),
              let numericValue = Double(split.number) else {
            return matched
        }
        let trimmedTransform = transform?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var workingValue = numericValue
        // When the Unit Book can convert the rule's unit into the standard unit, it does; a
        // hand-written transform only applies to units the book cannot relate.
        if let converted = convertUnit(numericValue, from: ruleUnit, to: standardUnit) {
            workingValue = converted
        } else if !trimmedTransform.isEmpty {
            let evaluator = ConditionTransformExpressionEvaluator()
            do {
                workingValue = try evaluator.evaluate(trimmedTransform, value: numericValue)
            } catch {
                warnings.append("condition '\(ruleID)' rule \(ruleIndex): transform '\(trimmedTransform)' invalid: \(error)")
                return matched
            }
        }
        var finalDecimal = Decimal(string: String(workingValue)) ?? Decimal(workingValue)
        if let precision = standardization.parsedPrecision {
            finalDecimal = roundToPrecision(finalDecimal, precision: precision)
        }
        return "\(formatDecimal(finalDecimal))\(standardUnit)"
    }

    private static func roundToPrecision(_ value: Decimal, precision: Decimal) -> Decimal {
        var v = value
        var p = precision
        var ratio = Decimal()
        NSDecimalDivide(&ratio, &v, &p, .plain)
        var rounded = Decimal()
        var ratioSource = ratio
        NSDecimalRound(&rounded, &ratioSource, 0, .plain)
        var result = Decimal()
        NSDecimalMultiply(&result, &rounded, &p, .plain)
        return result
    }

    private static func splitNumericUnitToken(_ token: String) -> (number: String, unit: String)? {
        let pattern = #"^(-?\d+(?:\.\d+)?)(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(token.startIndex..<token.endIndex, in: token)
        guard let match = regex.firstMatch(in: token, options: [], range: range),
              match.numberOfRanges == 3,
              let numberRange = Range(match.range(at: 1), in: token),
              let unitRange = Range(match.range(at: 2), in: token) else {
            return nil
        }
        let number = String(token[numberRange])
        let unit = String(token[unitRange])
        guard !number.isEmpty, !unit.isEmpty else {
            return nil
        }
        return (number: number, unit: unit)
    }

    private static func formatDecimal(_ value: Decimal) -> String {
        var mutable = value
        let raw = NSDecimalString(&mutable, Locale(identifier: "en_US_POSIX"))
        guard raw.contains(".") else {
            return raw
        }
        var normalized = raw
        while normalized.hasSuffix("0") {
            normalized.removeLast()
        }
        if normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        return normalized
    }
}
