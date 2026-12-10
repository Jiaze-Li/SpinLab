import Foundation

/// Reconciles a computed metric's unit with the unit of the Result Definition the user picked
/// (Task 12), using the `UnitBook`. Units of the same dimension convert; different dimensions are
/// refused; a Definition unit the book cannot read is the user's call: the number is written
/// unchanged only after they confirm.
package enum ResultUnitConversion {
    package enum Outcome: Equatable {
        /// Same unit: the value is written as is.
        case identical(value: Double)
        /// Compatible unit: `value` is the converted number that would be written.
        case converted(value: Double, note: String)
        /// The book cannot compare the two units: `value` is unchanged and needs the user's confirmation.
        case unverified(value: Double, warning: String)
        /// Nothing may be written.
        case rejected(reason: String)

        package var writableValue: Double? {
            switch self {
            case let .identical(value): return value
            case let .converted(value, _): return value
            case let .unverified(value, _): return value
            case .rejected: return nil
            }
        }

        package var needsConfirmation: Bool {
            if case .unverified = self { return true }
            return false
        }
    }

    package static func convert(_ value: Double, from canonicalUnit: String, to definitionUnit: String) -> Outcome {
        guard value.isFinite else { return .rejected(reason: "The computed value is not a finite number.") }
        let source = canonicalUnit.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = definitionUnit.trimmingCharacters(in: .whitespacesAndNewlines)
        if !target.isEmpty, source == target { return .identical(value: value) }
        guard !target.isEmpty else {
            return .unverified(value: value, warning: "This Result Definition has no unit. The number will be written unchanged; it is in \(source).")
        }
        // The computed unit is the app's own; if the book cannot read it, that is a defect, not the user's call.
        guard let from = UnitBook.parse(source) else {
            return .rejected(reason: "The computed unit \(source) is not supported for assignment.")
        }
        guard let to = UnitBook.parse(target) else {
            return .unverified(value: value, warning: "SpinLab cannot read the unit \(target), so it cannot convert. The number, which is in \(source), will be written unchanged as \(target).")
        }
        guard let result = UnitBook.convert(value, from: from, to: to) else {
            return .rejected(reason: "The Definition unit \(target) measures a different quantity than \(source).")
        }
        guard result.isFinite else { return .rejected(reason: "The converted value is not a finite number.") }
        if from == to { return .identical(value: result) }
        return .converted(value: result, note: note(source: source, from: from, target: target, to: to))
    }

    private static func note(source: String, from: PhysicalUnit, target: String, to: PhysicalUnit) -> String {
        // A convention is shown by its definition; a pure prefix change by its factor.
        if let convention = UnitBook.conventions.first(where: { $0.unit == from || $0.unit == to })?.definition {
            return convention
        }
        let power = from.tenExponent - to.tenExponent
        let factor = abs(power) > 6 ? "10^\(power)"
            : power >= 0 ? String(Int(pow(10.0, Double(power)))) : "1/\(Int(pow(10.0, Double(-power))))"
        return "1 \(source) = \(factor) \(target)"
    }
}
