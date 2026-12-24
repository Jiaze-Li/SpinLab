import Foundation

/// The text of a numeric Batch or Sample field: the number and the unit of that field.
enum NumericFieldText {
    /// The ONE unit table for numeric tags, derived from the canonical `NewSampleFormSchema`
    /// plus the units of older field names.
    static let units: [String: String] = {
        var units: [String: String] = [
            "能量": "mJ",
            "电压": "kV"
        ]
        for field in NewSampleFormSchema.shared.numberFields where !field.unit.isEmpty {
            units[field.tag] = field.unit
        }
        return units
    }()

    static func text(_ number: Double, field: String) -> String {
        guard let unit = units[field] else { return plain(number) }
        return "\(plain(number)) \(unit)"
    }

    static func plain(_ number: Double) -> String {
        number.rounded() == number ? String(Int(number)) : String(number)
    }
}
