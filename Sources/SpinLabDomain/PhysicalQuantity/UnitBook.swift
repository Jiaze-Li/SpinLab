import Foundation

/// A unit read by the `UnitBook`: what it measures, and how its number relates to the SI base units.
/// A value `v` in this unit is `v × factor × 10^tenExponent + offset` in base units.
package struct PhysicalUnit: Hashable, Sendable {
    package var dimension: UnitDimension
    package var tenExponent: Int
    /// Part of the scale that is not a power of ten (radian only).
    package var factor: Double
    /// Zero point in base units (degree Celsius only).
    package var offset: Double
}

/// Exponents of the base dimensions. Angle is kept as its own dimension so that an angle never
/// converts into a plain number.
package struct UnitDimension: Hashable, Sendable {
    package var length = 0
    package var mass = 0
    package var time = 0
    package var current = 0
    package var temperature = 0
    package var angle = 0

    fileprivate func adding(_ other: UnitDimension, times power: Int) -> UnitDimension {
        UnitDimension(
            length: length + other.length * power, mass: mass + other.mass * power,
            time: time + other.time * power, current: current + other.current * power,
            temperature: temperature + other.temperature * power, angle: angle + other.angle * power)
    }
}

extension PhysicalUnit {
    /// Quotient unit `self / other`, when neither has a shifted zero.
    package func divided(by other: PhysicalUnit) -> PhysicalUnit? {
        guard offset == 0, other.offset == 0 else { return nil }
        return PhysicalUnit(
            dimension: dimension.adding(other.dimension, times: -1),
            tenExponent: tenExponent - other.tenExponent,
            factor: factor / other.factor,
            offset: 0
        )
    }
}

/// The one unit book of the app (#404). It lists base units, SI prefixes and a few explicit
/// conventions; a compound unit is never listed, it is parsed into (scale, dimension) at use.
/// Two units convert when their dimensions are equal. A number's multiplier is part of the number,
/// so a unit text containing a factor such as `10⁻²` is not a unit.
///
/// The book is supplied by the app, versioned with it, and not editable. `C` means degree Celsius
/// here (as in filenames and stored mappings); the coulomb is not in the book.
package enum UnitBook {
    package struct Entry: Sendable, Identifiable {
        /// How the book writes the unit.
        package let symbol: String
        package let name: String
        /// Other accepted spellings. Matching is case-sensitive.
        package let otherSpellings: [String]
        package let unit: PhysicalUnit
        /// For a convention: how it is defined.
        package let definition: String?

        package var id: String { symbol }

        init(_ symbol: String, _ name: String, _ dimension: UnitDimension, spellings: [String] = [],
             tenExponent: Int = 0, factor: Double = 1, offset: Double = 0, definition: String? = nil) {
            self.symbol = symbol
            self.name = name
            otherSpellings = spellings
            unit = PhysicalUnit(dimension: dimension, tenExponent: tenExponent, factor: factor, offset: offset)
            self.definition = definition
        }
    }

    package struct Prefix: Sendable, Identifiable {
        package let symbol: String
        package let name: String
        package let otherSpellings: [String]
        package let tenExponent: Int

        package var id: String { symbol }

        init(_ symbol: String, _ name: String, _ tenExponent: Int, spellings: [String] = []) {
            self.symbol = symbol
            self.name = name
            self.tenExponent = tenExponent
            otherSpellings = spellings
        }
    }

    // MARK: - The book

    private static let magneticFlux = UnitDimension(mass: 1, time: -2, current: -1)
    private static let resistance = UnitDimension(length: 2, mass: 1, time: -3, current: -2)

    package static let baseUnits: [Entry] = [
        Entry("m", "metre", UnitDimension(length: 1)),
        // The kilogram is the SI base unit; the gram is listed so that prefixes work.
        Entry("g", "gram", UnitDimension(mass: 1), tenExponent: -3),
        Entry("s", "second", UnitDimension(time: 1)),
        Entry("A", "ampere", UnitDimension(current: 1)),
        Entry("K", "kelvin", UnitDimension(temperature: 1)),
        Entry("V", "volt", UnitDimension(length: 2, mass: 1, time: -3, current: -1)),
        Entry("Ω", "ohm", resistance, spellings: ["ohm", "Ohm", "OHM", "ohms", "Ohms"]),
        Entry("S", "siemens", UnitDimension(length: -2, mass: -1, time: 3, current: 2)),
        Entry("T", "tesla", magneticFlux),
        Entry("Hz", "hertz", UnitDimension(time: -1), spellings: ["hertz"]),
        Entry("N", "newton", UnitDimension(length: 1, mass: 1, time: -2)),
        Entry("Pa", "pascal", UnitDimension(length: -1, mass: 1, time: -2)),
        Entry("J", "joule", UnitDimension(length: 2, mass: 1, time: -2)),
        Entry("W", "watt", UnitDimension(length: 2, mass: 1, time: -3)),
        Entry("F", "farad", UnitDimension(length: -2, mass: -1, time: 4, current: 2)),
        Entry("H", "henry", UnitDimension(length: 2, mass: 1, time: -2, current: -2)),
        Entry("deg", "degree (angle)", UnitDimension(angle: 1), spellings: ["degree", "°"])
    ]

    /// Units that are not SI; each states its definition. None of them takes a prefix.
    package static let conventions: [Entry] = [
        Entry("Oe", "oersted", magneticFlux, spellings: ["oe", "OE"], tenExponent: -4, definition: "1 Oe = 10⁻⁴ T"),
        Entry("°C", "degree Celsius", UnitDimension(temperature: 1), spellings: ["C", "℃", "degC"],
              offset: 273.15, definition: "K = °C + 273.15"),
        Entry("rad", "radian", UnitDimension(angle: 1), spellings: ["radian"],
              factor: 180 / Double.pi, definition: "1 rad = 180/π deg")
    ]

    package static let prefixes: [Prefix] = [
        Prefix("f", "femto", -15, spellings: ["femto"]),
        Prefix("p", "pico", -12, spellings: ["pico"]),
        Prefix("n", "nano", -9, spellings: ["nano"]),
        // Micro sign, Greek mu and the ASCII stand-in.
        Prefix("μ", "micro", -6, spellings: ["\u{00B5}", "u", "micro"]),
        Prefix("m", "milli", -3, spellings: ["milli"]),
        Prefix("c", "centi", -2, spellings: ["centi"]),
        Prefix("k", "kilo", 3, spellings: ["kilo"]),
        Prefix("M", "mega", 6, spellings: ["mega"]),
        Prefix("G", "giga", 9, spellings: ["giga"]),
        Prefix("T", "tera", 12, spellings: ["tera"])
    ]

    private static let baseBySpelling = bySpelling(baseUnits)
    private static let conventionsBySpelling = bySpelling(conventions)

    private static func bySpelling(_ entries: [Entry]) -> [String: Entry] {
        Dictionary(uniqueKeysWithValues: entries.flatMap { entry in
            ([entry.symbol] + entry.otherSpellings).map { ($0, entry) }
        })
    }

    // MARK: - Parsing

    private static let superscripts: [Character: Character] = [
        "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4",
        "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9", "⁻": "-"
    ]
    private static let multiplicationSigns: Set<Character> = ["·", "⋅", "*", " "]

    /// Reads a unit text such as `mΩ·μm³·V⁻²`, `Ohm*m^3/V^2` or `S/m`. Factors are joined by `·`, `*`
    /// or a space; an exponent is `^n` or superscript digits; `/` divides by the one factor after it.
    /// `nil` when the book cannot read the text, including the ambiguous `a/b·c`.
    package static func parse(_ text: String) -> PhysicalUnit? {
        let normalized = text
            .replacingOccurrences(of: "\u{2126}", with: "Ω")   // ohm sign → Greek capital omega
            .replacingOccurrences(of: "\u{2212}", with: "-")   // minus sign
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        var factors: [(text: String, divides: Bool)] = []
        var current = ""
        var divides = false
        var sawSlash = false
        for character in normalized {
            if character == "/" {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { factors.append((trimmed, divides)) }
                // "/" needs a factor before it, and two in a row are not a unit.
                guard !factors.isEmpty, !(divides && trimmed.isEmpty) else { return nil }
                current = ""
                divides = true
                sawSlash = true
            } else if multiplicationSigns.contains(character) {
                // Spaces around "/" belong to the slash, not to a multiplication.
                guard !current.isEmpty else { continue }
                factors.append((current, divides))
                current = ""
                divides = false
            } else {
                // A factor following a divided one without its own "/" is ambiguous.
                if current.isEmpty, sawSlash, !divides { return nil }
                current.append(character)
            }
        }
        if !current.isEmpty { factors.append((current, divides)) } else if divides { return nil }

        var result = PhysicalUnit(dimension: UnitDimension(), tenExponent: 0, factor: 1, offset: 0)
        for item in factors {
            guard let (symbol, exponent) = splitExponent(item.text), let unit = atom(symbol) else { return nil }
            let power = item.divides ? -exponent : exponent
            if unit.offset != 0 {
                // A shifted zero only means something for a temperature on its own.
                guard factors.count == 1, power == 1 else { return nil }
                result.offset = unit.offset
            }
            result.dimension = result.dimension.adding(unit.dimension, times: power)
            result.tenExponent += unit.tenExponent * power
            result.factor *= pow(unit.factor, Double(power))
        }
        return result
    }

    /// The unit written directly after a number, as in a filename token or a condition value
    /// (`300K`, `0.5T`). Here a bare `k` is read as kelvin; everywhere else `k` is the kilo prefix.
    package static func parseAfterNumber(_ text: String) -> PhysicalUnit? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return parse(trimmed == "k" ? "K" : trimmed)
    }

    private static func splitExponent(_ factor: String) -> (symbol: String, exponent: Int)? {
        if let caret = factor.firstIndex(of: "^") {
            guard let exponent = Int(factor[factor.index(after: caret)...]), exponent != 0 else { return nil }
            return (String(factor[..<caret]), exponent)
        }
        guard let start = factor.firstIndex(where: { superscripts[$0] != nil }) else { return (factor, 1) }
        let digits = factor[start...].compactMap { superscripts[$0] }
        guard digits.count == factor[start...].count, let exponent = Int(String(digits)), exponent != 0 else { return nil }
        return (String(factor[..<start]), exponent)
    }

    /// One symbol: a listed unit, or a prefix followed by a base unit.
    private static func atom(_ symbol: String) -> PhysicalUnit? {
        if let entry = baseBySpelling[symbol] ?? conventionsBySpelling[symbol] { return entry.unit }
        for prefix in prefixes {
            for spelling in [prefix.symbol] + prefix.otherSpellings where symbol.hasPrefix(spelling) {
                if let entry = baseBySpelling[String(symbol.dropFirst(spelling.count))] {
                    var unit = entry.unit
                    unit.tenExponent += prefix.tenExponent
                    return unit
                }
            }
        }
        return nil
    }

    // MARK: - Conversion

    /// `value` expressed in `target`; `nil` when the two measure different things.
    package static func convert(_ value: Double, from source: PhysicalUnit, to target: PhysicalUnit) -> Double? {
        guard source.dimension == target.dimension else { return nil }
        if source == target { return value }
        if source.offset == 0, target.offset == 0 {
            let ratio = source.factor / target.factor
            return scaled(ratio == 1 ? value : value * ratio, by: source.tenExponent - target.tenExponent)
        }
        let inBase = scaled(value * source.factor, by: source.tenExponent) + source.offset
        return scaled((inBase - target.offset) / target.factor, by: -target.tenExponent)
    }

    /// Conversion between two symbols the app itself defines (the typed units of stored tables).
    /// Tests check every such symbol; should one still fail, the result is not a number, which no
    /// write path accepts.
    package static func convert(_ value: Double, fromSymbol source: String, toSymbol target: String) -> Double {
        guard let from = parse(source), let to = parse(target) else { return .nan }
        return convert(value, from: from, to: to) ?? .nan
    }

    /// Converts a slope `dy / dx` from `(fromY / fromX)` to `(toY / toX)`.
    package static func convertSlope(
        _ value: Double,
        fromX sourceX: String,
        fromY sourceY: String,
        toX targetX: String,
        toY targetY: String
    ) -> Double? {
        guard let fx = parse(sourceX), let fy = parse(sourceY),
              let tx = parse(targetX), let ty = parse(targetY),
              let sourceSlope = fy.divided(by: fx),
              let targetSlope = ty.divided(by: tx) else { return nil }
        return convert(value, from: sourceSlope, to: targetSlope)
    }

    /// `value × 10^power`, dividing by an exact power of ten for negative powers.
    private static func scaled(_ value: Double, by power: Int) -> Double {
        if power == 0 { return value }
        let factor = pow(10.0, Double(abs(power)))
        return power > 0 ? value * factor : value / factor
    }
}
