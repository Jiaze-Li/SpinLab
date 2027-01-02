import CoreGraphics
import Foundation

/// Single entry point for the Plot Standard blue-to-red temperature/field gradient and temperature-series styling.
enum PlotColorPalette {

    /// Linear 6-stop gradient from `specs/05_PLOT_RULES.md#combined-figures` (blue = cold/low, red = hot/high).
    static let temperatureStops: [String] = [
        "#1E3A8A",
        "#2563EB",
        "#0891B2",
        "#059669",
        "#EA580C",
        "#B91C1C",
    ]

    /// Maps normalized position `t` in `[0, 1]` onto the 6-stop blue-to-red gradient as uppercase `#RRGGBB`.
    static func gradientHex(at position: Double) -> String {
        let clamped = max(0.0, min(1.0, position.isFinite ? position : 0.0))
        let scaled = clamped * Double(temperatureStops.count - 1)
        let lo = Int(floor(scaled))
        let hi = min(temperatureStops.count - 1, lo + 1)
        let frac = scaled - Double(lo)
        guard let c0 = rgb(fromHex: temperatureStops[lo]),
              let c1 = rgb(fromHex: temperatureStops[hi]) else {
            return temperatureStops[0]
        }
        let r = clampByte(c0.r + (c1.r - c0.r) * frac)
        let g = clampByte(c0.g + (c1.g - c0.g) * frac)
        let b = clampByte(c0.b + (c1.b - c0.b) * frac)
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Assigns one gradient hex color per distinct finite temperature (sorted ascending by rank).
    static func temperatureColorMap(for temperatures: [Double]) -> [Double: String] {
        let ordered = Array(Set(temperatures.filter(\.isFinite))).sorted()
        guard !ordered.isEmpty else { return [:] }
        let denom = Double(max(ordered.count - 1, 1))
        var map: [Double: String] = [:]
        map.reserveCapacity(ordered.count)
        for (i, temp) in ordered.enumerated() {
            map[temp] = gradientHex(at: Double(i) / denom)
        }
        return map
    }

    /// Parses temperature strings like `"50"`, `"50 K"`, `"50K"`, `"12.5 K"` into kelvin.
    static func parseTemperatureK(from raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withoutUnit: Substring
        if trimmed.hasSuffix("K") || trimmed.hasSuffix("k") {
            withoutUnit = trimmed.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)[...]
        } else {
            withoutUnit = trimmed[...]
        }
        guard let value = Double(withoutUnit), value.isFinite else { return nil }
        return value
    }

    /// Parses `#RRGGBB` into an opaque DeviceRGB `CGColor`.
    static func cgColor(fromHex hex: String) -> CGColor? {
        guard let c = rgb(fromHex: hex) else { return nil }
        return CGColor(red: c.r / 255.0, green: c.g / 255.0, blue: c.b / 255.0, alpha: 1.0)
    }

    /// Resolves `[seriesIndex: hexColor]` when a chart represents temperature-varying curves
    /// without explicit per-series color slots or hex overrides.
    static func resolveTemperatureStyling(
        for series: [WorkbenchPlotSeries],
        legendDimension: String?
    ) -> [Int: String]? {
        guard series.count >= 2 else { return nil }
        guard series.allSatisfy({ $0.colorSlot == nil && $0.colorHex == nil }) else { return nil }

        let parsedTemps: [Double?] = series.map { s in
            parseTemperatureK(from: s.metadata["temperature"]) ?? parseTemperatureK(from: s.label)
        }
        let validTemps = parsedTemps.compactMap { $0 }

        let isTempVarying: Bool
        if legendDimension == "Temperature (K)" {
            isTempVarying = validTemps.count >= 2
        } else if legendDimension == nil {
            isTempVarying = validTemps.count == series.count && Set(validTemps).count >= 2
        } else {
            isTempVarying = false
        }
        guard isTempVarying else { return nil }

        let colorMap = temperatureColorMap(for: validTemps)
        var result: [Int: String] = [:]
        result.reserveCapacity(series.count)
        for (index, maybeTemp) in parsedTemps.enumerated() {
            if let temp = maybeTemp, let hex = colorMap[temp] {
                result[index] = hex
            }
        }
        return result.isEmpty ? nil : result
    }

    // MARK: - Helpers

    private static func rgb(fromHex hex: String) -> (r: Double, g: Double, b: Double)? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        return (
            r: Double((value >> 16) & 0xFF),
            g: Double((value >> 8) & 0xFF),
            b: Double(value & 0xFF)
        )
    }

    private static func clampByte(_ value: Double) -> Int {
        max(0, min(255, Int(value.rounded())))
    }
}
