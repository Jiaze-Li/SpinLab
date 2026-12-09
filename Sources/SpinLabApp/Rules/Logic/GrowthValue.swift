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

enum GrowthDigest {
    static func hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
