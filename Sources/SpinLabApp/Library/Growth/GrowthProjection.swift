import Foundation

/// The one derived, rebuildable query projection of Growth (design-growth-data-contract §8): Detail, Search,
/// Compare, the Web export and the phone pages read this shape, never the stored parameters through their
/// own alias or unit logic. It is not an authority: it is rebuilt from `batch.json.growths` every time.
struct GrowthProjection: Codable, Equatable, Sendable {
    struct Parameter: Codable, Equatable, Sendable {
        var tag: String
        var label: String
        var unit: String?
        var kind: String
        /// The stored canonical value (number, string or bool).
        var value: GrowthValue
        var display: String
    }

    struct Pending: Codable, Equatable, Sendable {
        var tag: String
        var label: String
        var raw: String
        var reason: String
    }

    struct Participant: Codable, Equatable, Sendable {
        var uid: String
        /// live | trashed | deleted
        var state: String
    }

    struct Growth: Codable, Equatable, Sendable, Identifiable {
        var id: String
        var batchId: String
        /// 0-based position in the Batch (the only order authority).
        var order: Int
        var typeId: String
        var typeLabel: String
        var occurredOn: String?
        var participants: [Participant]
        var parameters: [Parameter]
        var pending: [Pending]
        /// Stale-edit fingerprint the phone Edit page must send back.
        var fingerprint: String
        /// Submission/operation IDs already applied (lets the phone show "in the Library").
        var operationIds: [String]
    }

    struct BatchTail: Codable, Equatable, Sendable {
        var batchId: String
        var tailGrowthId: String?
    }

    struct TypeForm: Codable, Equatable, Sendable {
        var growthType: String
        var label: String
        var rulesVersion: String
        var fields: [Field]

        struct Field: Codable, Equatable, Sendable {
            var tag: String
            var label: String
            var kind: String
            var unit: String?
            var required: Bool
            var options: [String]?
            var `default`: String?
        }
    }

    /// One published Tag definition (the Tag Dictionary's name, kind and canonical unit). The whole dictionary is
    /// published, whether or not any Sample has a value for the Tag yet.
    struct TagDefinition: Codable, Equatable, Sendable {
        var id: String
        var label: String
        var kind: String
        var unit: String?
    }

    var schemaVersion = 1
    var rulesVersion: String
    var tags: [TagDefinition]
    var forms: [TypeForm]
    var batches: [BatchTail]
    var growths: [Growth]

    /// Growth rows that a Sample took part in, in real growth order, with that Sample's own layer number.
    func layers(forSampleUID uid: String) -> [(layer: Int, growth: Growth)] {
        growths.filter { $0.participants.contains { $0.uid == uid } }
            .sorted { ($0.batchId, $0.order) < ($1.batchId, $1.order) }
            .enumerated().map { ($0 + 1, $1) }
    }

    static func build(rootURL: URL, store: LibraryStore, rules: GrowthRules,
                      labOptions: [String] = [], materialOptions: [String] = []) throws -> GrowthProjection {
        let forms: [TypeForm] = GrowthFormDefinition.availableTypes(rules: rules).compactMap { type in
            guard let def = GrowthFormDefinition.make(rules: rules, growthTypeID: type.id, labOptions: labOptions, materialOptions: materialOptions) else { return nil }
            return TypeForm(growthType: def.growthTypeID, label: def.growthTypeLabel, rulesVersion: def.rulesVersion, fields: def.fields.map {
                TypeForm.Field(tag: $0.tagID, label: $0.label, kind: $0.kind.rawValue, unit: $0.unit, required: $0.isRequired,
                               options: $0.options.isEmpty ? nil : $0.options, default: $0.defaultText)
            })
        }
        var tails: [BatchTail] = []
        var growths: [Growth] = []
        let index = try store.readOnlyCompleteIndex(rootURL: rootURL)
        for batchID in index.batches.map(\.id).sorted() {
            let record = try store.loadGrowthRecord(batchID: batchID, rootURL: rootURL)
            guard record.usesGrowthContract else { continue }
            tails.append(BatchTail(batchId: batchID, tailGrowthId: record.growths.last?.id))
            for (position, growth) in record.growths.enumerated() {
                let states = store.growthParticipantStates(of: growth, batchID: batchID, rootURL: rootURL)
                let config = rules.config(for: growth.growthTypeId)
                var ordered = config?.tagIDs.filter { growth.parameters[$0] != nil } ?? []
                ordered += growth.parameters.keys.filter { !ordered.contains($0) }.sorted()
                growths.append(Growth(
                    id: growth.id, batchId: batchID, order: position, typeId: growth.growthTypeId,
                    typeLabel: config?.label ?? growth.growthTypeId, occurredOn: growth.occurredOn,
                    participants: growth.sampleUIDs.map { uid in
                        Participant(uid: uid, state: states[uid].map { s -> String in
                            switch s { case .live: return "live"; case .trashed: return "trashed"; case .deleted: return "deleted" }
                        } ?? "deleted")
                    },
                    parameters: ordered.compactMap { tag in
                        guard let value = growth.parameters[tag] else { return nil }
                        let def = GrowthTagDictionary.tag(tag)
                        return Parameter(tag: tag, label: def?.label ?? tag, unit: def?.canonicalUnit, kind: def?.kind.rawValue ?? "text",
                                         value: value, display: GrowthLayerPresenter.valueText(value, tag: def))
                    },
                    pending: growth.pending.map { Pending(tag: $0.key, label: GrowthTagDictionary.tag($0.key)?.label ?? $0.key, raw: $0.raw, reason: $0.reason.rawValue) },
                    fingerprint: growth.fingerprint,
                    operationIds: [growth.creation.id] + growth.appliedEdits.map(\.id)))
            }
        }
        let tags = GrowthTagDictionary.tags.map { TagDefinition(id: $0.id, label: $0.label, kind: $0.kind.rawValue, unit: $0.canonicalUnit) }
        return GrowthProjection(rulesVersion: rules.version, tags: tags, forms: forms, batches: tails, growths: growths)
    }

    static let fileName = "growth_projection.json"

    /// Writes the derived projection beside the Library index (V2 only; a V1 Library gets none and any stale file is removed).
    @discardableResult
    /// `rules` is only read for a V2 Library: a broken Growth configuration never blocks a V1 publish.
    static func write(rootURL: URL, store: LibraryStore, rules: @autoclosure () throws -> GrowthRules,
                      labOptions: [String] = [], materialOptions: [String] = []) throws -> URL? {
        let url = store.indexDirectoryURL(rootURL).appending(path: fileName)
        guard store.resolveLayout(at: rootURL).isV2 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        let projection = try build(rootURL: rootURL, store: store, rules: rules(), labOptions: labOptions, materialOptions: materialOptions)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(projection).write(to: url, options: .atomic)
        return url
    }
}
