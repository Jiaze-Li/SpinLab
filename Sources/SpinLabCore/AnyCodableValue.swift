import Foundation

/// Any JSON value, kept as it was read.
package enum AnyCodableValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AnyCodableValue])
    case object([String: AnyCodableValue])

    package init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([AnyCodableValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: AnyCodableValue].self)) }
    }

    package func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(v): try c.encode(v)
        case let .number(v): try c.encode(v)
        case let .string(v): try c.encode(v)
        case let .array(v): try c.encode(v)
        case let .object(v): try c.encode(v)
        }
    }

    package var jsonObject: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(v): return v
        case let .number(v): return v
        case let .string(v): return v
        case let .array(v): return v.map(\.jsonObject)
        case let .object(v): return v.mapValues(\.jsonObject)
        }
    }
}
