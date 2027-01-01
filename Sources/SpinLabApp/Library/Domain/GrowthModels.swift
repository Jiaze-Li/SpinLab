import CryptoKit
import Foundation

/// Batch growth records, their provenance and per-layer values.
struct GrowthProvenance: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        /// The value was typed/stored as the canonical value.
        case entered
        /// The value was derived from the raw text (unit conversion or composite expansion).
        case converted
        /// The value was inferred from other text in the same input (e.g. an attenuator mention).
        case inferred
        /// The value came from a confirmed default, never from the user's input.
        case defaulted
    }

    var kind: Kind
    var raw: String?
    var rule: String?
}

struct GrowthPendingItem: Codable, Hashable, Sendable {
    enum Reason: String, Codable, Hashable, Sendable {
        case unrecognizedField
        case unparseable
        case unsupportedUnit
        case ambiguousValue
        case missingYear
        case notInConfiguredOptions
    }

    var key: String
    var raw: String
    var reason: Reason
}

struct GrowthOperationRecord: Codable, Hashable, Sendable {
    var id: String
    /// Digest of the submitted request, so a replay is recognised and a reused operation ID with a
    /// different payload is refused.
    var digest: String
}

/// One real growth operation, stored once in its Batch. `Batch.growths` array order is the only
/// authority for the order growths happened in; `occurredOn` is evidence and display only.
struct LibraryGrowth: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var growthTypeId: String
    /// `YYYY-MM-DD`, or nil when unknown. Never a made-up time of day.
    var occurredOn: String?
    var sampleUIDs: [String]
    var parameters: [String: GrowthValue]
    var provenance: [String: GrowthProvenance]
    var pending: [GrowthPendingItem]
    var rulesVersion: String
    var creation: GrowthOperationRecord
    var appliedEdits: [GrowthOperationRecord]
    /// System record time, separate from `occurredOn`.
    var recordedAt: Date
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, growthTypeId, occurredOn, sampleUIDs, parameters, provenance, pending
        case rulesVersion, creation, appliedEdits, recordedAt, updatedAt
    }

    init(
        id: String, growthTypeId: String, occurredOn: String?, sampleUIDs: [String],
        parameters: [String: GrowthValue], provenance: [String: GrowthProvenance] = [:],
        pending: [GrowthPendingItem] = [], rulesVersion: String, creation: GrowthOperationRecord,
        appliedEdits: [GrowthOperationRecord] = [], recordedAt: Date, updatedAt: Date
    ) {
        self.id = id
        self.growthTypeId = growthTypeId
        self.occurredOn = occurredOn
        self.sampleUIDs = sampleUIDs
        self.parameters = parameters
        self.provenance = provenance
        self.pending = pending
        self.rulesVersion = rulesVersion
        self.creation = creation
        self.appliedEdits = appliedEdits
        self.recordedAt = recordedAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        growthTypeId = try c.decode(String.self, forKey: .growthTypeId)
        occurredOn = try c.decodeIfPresent(String.self, forKey: .occurredOn)
        sampleUIDs = try c.decode([String].self, forKey: .sampleUIDs)
        let rawParameters = try c.decode([String: GrowthValue].self, forKey: .parameters)
        var typed: [String: GrowthValue] = [:]
        for (tagID, value) in rawParameters {
            if let tag = GrowthTagDictionary.tag(tagID) {
                guard let coerced = value.coerced(to: tag.kind) else {
                    throw DecodingError.dataCorruptedError(forKey: .parameters, in: c,
                                                           debugDescription: "Value of \(tagID) does not match its Tag type")
                }
                typed[tagID] = coerced
            } else {
                typed[tagID] = value
            }
        }
        parameters = typed
        provenance = try c.decodeIfPresent([String: GrowthProvenance].self, forKey: .provenance) ?? [:]
        pending = try c.decodeIfPresent([GrowthPendingItem].self, forKey: .pending) ?? []
        rulesVersion = try c.decode(String.self, forKey: .rulesVersion)
        creation = try c.decode(GrowthOperationRecord.self, forKey: .creation)
        appliedEdits = try c.decodeIfPresent([GrowthOperationRecord].self, forKey: .appliedEdits) ?? []
        recordedAt = try c.decode(Date.self, forKey: .recordedAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    /// Content fingerprint over everything an Edit can change: Growth Type, occurrence date,
    /// canonical parameters and the participating Sample UIDs (as stored, in order). Used for the
    /// stale-edit check; no revision history is kept.
    var fingerprint: String {
        var lines = ["type=\(growthTypeId)", "on=\(occurredOn ?? "-")", "samples=\(sampleUIDs.joined(separator: ","))"]
        for key in parameters.keys.sorted() {
            lines.append("p.\(key)=\(parameters[key]?.canonicalText ?? "")")
        }
        let digest = SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// What a Batch's `growths` section holds on disk.
struct GrowthBatchRecord: Hashable, Sendable {
    static let supportedSchemaVersion = 1
    var schemaVersion: Int?
    var growths: [LibraryGrowth]

    /// A Batch that has adopted the Growth contract carries the schema marker.
    var usesGrowthContract: Bool { schemaVersion != nil }

    /// One dictionary of numeric Tag values per layer, in record order.
    func layerNumbers(forSampleUID uid: String) -> [[String: Double]] {
        layers(forSampleUID: uid).map { layer in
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

    /// The layers a Sample took part in, in real growth order, derived from the Batch's growths.
    func layers(forSampleUID uid: String) -> [LibraryGrowth] {
        growths.filter { $0.sampleUIDs.contains(uid) }
    }
}
