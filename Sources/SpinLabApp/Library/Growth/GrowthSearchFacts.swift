import Foundation

/// Numeric Growth facts for search/compare, read per layer from the standard Growth records (Tag IDs).
/// Layers are never flattened into one Sample value: a query matches when one single layer satisfies all of its
/// numeric conditions. A Batch that has Growth records is answered by them alone (legacy values are no second authority).
/// Unknown / pending / non-numeric values are simply absent, so "missing" stays distinguishable from "0".
enum GrowthSearchFacts {
    /// Query field (the UI/search vocabulary) → Tag IDs that answer it.
    static func tagIDs(forField field: String) -> [String] {
        switch field {
        case "生长温度", "温度", "growthTemperature": return ["growthTemperature"]
        case "氧压", "oxygenPressure": return ["oxygenPressure"]
        case "能量": return ["frontEnergy"]  // the historical energy field; Laser Output Energy is a different quantity
        case "电压": return ["laserVoltage"]
        default: return GrowthTagDictionary.tag(field) != nil ? [field] : []
        }
    }

    /// One dictionary of numeric Tag values per layer, in record order.
    static func layerNumbers(forSampleUID uid: String, in record: GrowthBatchRecord) -> [[String: Double]] {
        record.layers(forSampleUID: uid).map { layer in
            var numbers: [String: Double] = [:]
            for (tag, value) in layer.parameters {
                switch value {
                case .double(let d): numbers[tag] = d
                case .integer(let i): numbers[tag] = Double(i)
                default: break
                }
            }
            return numbers
        }
    }

    /// `true`/`false` when at least one layer carries one of the Tags; `nil` when no layer has a value
    /// (the caller then falls back to its text rule instead of treating missing as a mismatch or a zero).
    static func matches(tagIDs: [String], expected: Double, tolerance: Double?, layers: [[String: Double]]) -> Bool? {
        var sawValue = false
        for layer in layers {
            for tag in tagIDs {
                guard let actual = layer[tag] else { continue }
                sawValue = true
                if abs(actual - expected) <= max(tolerance ?? 0, 1e-9) { return true }
            }
        }
        return sawValue ? false : nil
    }

    struct Condition: Sendable {
        var tagIDs: [String]
        var expected: Double
        var tolerance: Double?
    }

    /// Index (0-based, record order) of the first layer that satisfies *every* condition on its own values.
    /// Conditions are never answered by different layers: a Sample with 700 °C in one layer and 200 mTorr
    /// in another does not match "700 °C and 200 mTorr". A missing value never matches.
    static func firstLayerSatisfying(_ conditions: [Condition], layers: [[String: Double]]) -> Int? {
        guard !conditions.isEmpty else { return nil }
        return layers.firstIndex { layer in
            conditions.allSatisfy { condition in
                condition.tagIDs.contains { tag in
                    guard let actual = layer[tag] else { return false }
                    return abs(actual - condition.expected) <= max(condition.tolerance ?? 0, 1e-9)
                }
            }
        }
    }
}
