import Foundation

/// What a Growth looks like to a person: English Tag labels with canonical units, then anything the
/// current configuration no longer lists, then the original text of values still waiting for confirmation.
/// Built from the stored Growth only, so removing a field from a Growth Type never hides a historical fact.
struct GrowthLayerDisplay: Equatable, Sendable, Identifiable {
    struct Row: Equatable, Sendable, Identifiable {
        var id: String
        var label: String
        var value: String
        var isPending: Bool
        var note: String?
    }

    var id: String
    var layerNumber: Int
    var typeLabel: String
    var date: String
    var rows: [Row]
    var participantCount: Int
}

enum GrowthLayerPresenter {
    static func valueText(_ value: GrowthValue, tag: GrowthTagDefinition?) -> String {
        let text: String
        switch value {
        case .text(let t): text = t
        case .double(let d): text = d.rounded() == d && abs(d) < 1e15 ? String(Int(d)) : String(d)
        case .integer(let i): text = String(i)
        case .boolean(let b): text = b ? "Yes" : "No"
        case .unknown: return "Unknown"
        }
        if let unit = tag?.canonicalUnit, tag?.kind != .text { return "\(text) \(unit)" }
        return text
    }

    static func display(_ growth: LibraryGrowth, layerNumber: Int, rules: GrowthRules) -> GrowthLayerDisplay {
        let config = rules.config(for: growth.growthTypeId)
        var ordered = config?.tagIDs.filter { growth.parameters[$0] != nil } ?? []
        // Stored parameters that the current configuration does not list stay visible (sorted, after the configured ones).
        ordered += growth.parameters.keys.filter { !ordered.contains($0) }.sorted()
        var rows: [GrowthLayerDisplay.Row] = ordered.compactMap { tagID in
            guard let value = growth.parameters[tagID] else { return nil }
            let tag = GrowthTagDictionary.tag(tagID)
            let provenance = growth.provenance[tagID]
            var note: String?
            if let p = provenance, p.kind != .entered { note = [p.kind.rawValue, p.raw.map { "from “\($0)”" }].compactMap { $0 }.joined(separator: " ") }
            return .init(id: tagID, label: tag?.label ?? tagID, value: valueText(value, tag: tag), isPending: false, note: note)
        }
        rows += growth.pending.map { item in
            .init(id: "pending.\(item.key)", label: GrowthTagDictionary.tag(item.key)?.label ?? item.key, value: item.raw, isPending: true,
                  note: "Needs confirmation (\(item.reason.rawValue))")
        }
        return GrowthLayerDisplay(id: growth.id, layerNumber: layerNumber, typeLabel: config?.label ?? growth.growthTypeId,
                                  date: growth.occurredOn ?? "Date unknown", rows: rows, participantCount: growth.sampleUIDs.count)
    }

    /// The layers a Sample took part in, in real growth order (Batch array order), numbered 1…n for that Sample.
    static func layers(forSampleUID uid: String, in record: GrowthBatchRecord, rules: GrowthRules) -> [GrowthLayerDisplay] {
        record.layers(forSampleUID: uid).enumerated().map { display($1, layerNumber: $0 + 1, rules: rules) }
    }
}
