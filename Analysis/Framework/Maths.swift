internal import Foundation

// The functions an analysis may need beyond Swift itself. Analyses import nothing of the system, so this file is where they come from.
// Whoever imports Foundation as well, like a test, gets its functions of the same name (`@_disfavoredOverload`).
@_disfavoredOverload public func exp(_ x: Double) -> Double { Foundation.exp(x) }
@_disfavoredOverload public func log(_ x: Double) -> Double { Foundation.log(x) }
@_disfavoredOverload public func pow(_ x: Double, _ y: Double) -> Double { Foundation.pow(x, y) }
@_disfavoredOverload public func cbrt(_ x: Double) -> Double { Foundation.cbrt(x) }
@_disfavoredOverload public func sin(_ x: Double) -> Double { Foundation.sin(x) }
@_disfavoredOverload public func cos(_ x: Double) -> Double { Foundation.cos(x) }
@_disfavoredOverload public func tan(_ x: Double) -> Double { Foundation.tan(x) }
@_disfavoredOverload public func asin(_ x: Double) -> Double { Foundation.asin(x) }
@_disfavoredOverload public func acos(_ x: Double) -> Double { Foundation.acos(x) }
@_disfavoredOverload public func atan(_ x: Double) -> Double { Foundation.atan(x) }
@_disfavoredOverload public func atan2(_ y: Double, _ x: Double) -> Double { Foundation.atan2(y, x) }
@_disfavoredOverload public func sinh(_ x: Double) -> Double { Foundation.sinh(x) }
@_disfavoredOverload public func cosh(_ x: Double) -> Double { Foundation.cosh(x) }
@_disfavoredOverload public func tanh(_ x: Double) -> Double { Foundation.tanh(x) }
@_disfavoredOverload public func erfc(_ x: Double) -> Double { Foundation.erfc(x) }
/// The logarithm of the gamma function, for x > 0.
@_disfavoredOverload public func logGamma(_ x: Double) -> Double { Foundation.lgamma(x) }

/// A number for a sentence, with so many digits that mean something: `significant(0.0021534)` is `0.00215`.
public func significant(_ value: Double, _ digits: Int = 3) -> String {
    let text = String(format: "%.\(digits)g", value)
    return text.contains("e+") && abs(value) < 1e15 ? String(format: "%.0f", value) : text
}

/// The same number on every machine: cut to so many digits.
public func rounded(_ value: Double, _ digits: Int = 5) -> Double {
    guard value.isFinite, abs(value) > 1e-300 else { return 0 }
    return Double(String(format: "%.\(digits - 1)e", value)) ?? value
}
