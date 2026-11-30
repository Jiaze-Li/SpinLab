import CryptoKit
import Foundation

/// A stored Growth parameter value. Unknown is only meaningful for Booleans and has a fixed
/// meaning (we do not know); it is never confused with `false` or `0`.
enum GrowthValue: Hashable, Sendable, Codable {
    case text(String)
    case double(Double)
    case integer(Int)
    case boolean(Bool)
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .unknown; return }
        if let value = try? container.decode(Bool.self) { self = .boolean(value); return }
        if let value = try? container.decode(Int.self) { self = .integer(value); return }
        if let value = try? container.decode(Double.self) { self = .double(value); return }
        if let value = try? container.decode(String.self) { self = .text(value); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported Growth parameter value")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .boolean(let value): try container.encode(value)
        case .unknown: try container.encodeNil()
        }
    }

    /// A stable text form used for fingerprints and duplicate-value comparison.
    var canonicalText: String {
        switch self {
        case .text(let value): return "s:\(value)"
        case .double(let value): return "d:\(value)"
        case .integer(let value): return "i:\(value)"
        case .boolean(let value): return "b:\(value)"
        case .unknown: return "?"
        }
    }

    /// Re-types a value decoded from JSON to the Tag's declared kind (JSON cannot tell `60` from `60.0`).
    func coerced(to kind: GrowthValueKind) -> GrowthValue? {
        switch (kind, self) {
        case (.double, .integer(let n)): return .double(Double(n))
        case (.double, .double): return self
        case (.integer, .integer): return self
        case (.integer, .double(let d)):
            guard d.isFinite, d == d.rounded(), abs(d) < Double(Int.max) else { return nil }
            return .integer(Int(d))
        case (.boolean, .boolean), (.boolean, .unknown): return self
        case (.text, .text), (.date, .text): return self
        default: return nil
        }
    }
}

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

    /// The layers a Sample took part in, in real growth order, derived from the Batch's growths.
    func layers(forSampleUID uid: String) -> [LibraryGrowth] {
        growths.filter { $0.sampleUIDs.contains(uid) }
    }
}

enum GrowthDigest {
    static func hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
