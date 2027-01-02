internal import Foundation

// The functions an analysis may need beyond Swift itself. Analyses import nothing of the system, so this file is where they come from.
public func exp(_ x: Double) -> Double { Foundation.exp(x) }
public func log(_ x: Double) -> Double { Foundation.log(x) }
public func pow(_ x: Double, _ y: Double) -> Double { Foundation.pow(x, y) }
public func cbrt(_ x: Double) -> Double { Foundation.cbrt(x) }
public func sin(_ x: Double) -> Double { Foundation.sin(x) }
public func cos(_ x: Double) -> Double { Foundation.cos(x) }
public func tan(_ x: Double) -> Double { Foundation.tan(x) }
public func asin(_ x: Double) -> Double { Foundation.asin(x) }
public func acos(_ x: Double) -> Double { Foundation.acos(x) }
public func atan(_ x: Double) -> Double { Foundation.atan(x) }
public func atan2(_ y: Double, _ x: Double) -> Double { Foundation.atan2(y, x) }
public func sinh(_ x: Double) -> Double { Foundation.sinh(x) }
public func cosh(_ x: Double) -> Double { Foundation.cosh(x) }
public func tanh(_ x: Double) -> Double { Foundation.tanh(x) }
public func erfc(_ x: Double) -> Double { Foundation.erfc(x) }
/// The logarithm of the gamma function, for x > 0.
public func logGamma(_ x: Double) -> Double { Foundation.lgamma(x) }

/// A number for a sentence, with so many digits that mean something: `significant(0.0021534)` is `0.00215`.
public func significant(_ value: Double, _ digits: Int = 3) -> String {
    abs(value) >= pow(10, Double(digits)) && abs(value) < 1e15 ? String(format: "%.0f", value) : String(format: "%.\(digits)g", value)
}

/// The same number on every machine: cut to so many digits.
public func rounded(_ value: Double, _ digits: Int = 5) -> Double {
    guard value.isFinite, abs(value) > 1e-300 else { return 0 }
    return Double(String(format: "%.\(digits - 1)e", value)) ?? value
}
