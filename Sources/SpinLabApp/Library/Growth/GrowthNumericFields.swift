import Foundation

/// The old numeric fields of a Batch or Sample (`numericTags`, `numericDisplay`) next to its Growth records: which
/// of them are growth conditions, and what they read once the Batch has Growth records. The old numbers of such a
/// Batch are never shown again, because its Growths are the only authority.
enum GrowthNumericFields {
    /// Names the old records used for each Tag, the one of the current New Sample form first.
    private static let names: [(tagID: String, keys: [String])] = [
        ("growthTemperature", ["生长温度", "温度"]), ("oxygenPressure", ["氧压"]), ("sampleHeight", ["样品高度"]),
        ("frontEnergy", ["镜前能量", "能量"]), ("laserOutputEnergy", ["激光器输出能量"]), ("laserVoltage", ["激光器电压"]),
        ("prePulseCount", ["预打次数"]), ("growthPulseCount", ["生长次数", "厚度"]), ("growthPulseFrequency", ["生长脉冲频率", "频率"])
    ]
    private static let growthKeys = Set(names.flatMap(\.keys))

    static func isGrowthCondition(_ key: String) -> Bool { growthKeys.contains(key) }

    /// The numbers to show for a Sample, by field name. Without Growth records: the stored ones, the Batch before
    /// the Sample. With them: each growth condition that is the same in every layer of the Sample, under the name
    /// this Batch already used (plot title templates refer to it), and the stored fields that are no growth condition.
    static func display(sample: LibrarySample, batch: LibraryBatch?, record: GrowthBatchRecord?) -> [String: String] {
        let stored = sample.numericDisplay.merging(batch?.numericDisplay ?? [:]) { $1 }
        guard let record, !record.growths.isEmpty else { return stored }
        var shown = stored.filter { !isGrowthCondition($0.key) }
        let layers = record.layers(forSampleUID: sample.sampleUID ?? sample.id)
        for (tagID, keys) in names {
            guard let value = layers.first?.parameters[tagID], value != .unknown,
                  layers.allSatisfy({ $0.parameters[tagID] == value }) else { continue }
            let used = keys.filter { stored[$0] != nil }
            for key in used.isEmpty ? [keys[0]] : used {
                shown[key] = GrowthLayerPresenter.valueText(value, tag: GrowthTagDictionary.tag(tagID))
            }
        }
        return shown
    }
}
