import Foundation
import SpinLabCore

enum PhoneOperationAckStatus: String, Codable, Equatable, Sendable {
    case applied
    case held
    case rejected
    case discarded
}

struct PhoneOperationReceipt: Codable, Equatable, Sendable {
    var reasonCode: String?
    var message: String?
    var appliedAt: String?
    var desktopVersion: String?

    enum CodingKeys: String, CodingKey {
        case reasonCode = "reason_code"
        case message
        case appliedAt = "applied_at"
        case desktopVersion = "desktop_version"
    }
}

struct PhoneOperationEnvelope: Codable, Equatable, Sendable {
    var operationId: String
    var kind: String
    var schemaVersion: Int
    var targetLibraryId: String
    var target: [String: AnyCodableValue]?
    var baseline: [String: AnyCodableValue]?
    var payload: [String: AnyCodableValue]
    var operationHash: String
    var clientCreatedAt: String?

    enum CodingKeys: String, CodingKey {
        case operationId = "operation_id"
        case kind
        case schemaVersion = "schema_version"
        case targetLibraryId = "target_library_id"
        case target
        case baseline
        case payload
        case operationHash = "operation_hash"
        case clientCreatedAt = "client_created_at"
    }
}

struct PhonePendingOperation: Equatable, Sendable {
    var operationId: String
    var kind: String
    var schemaVersion: Int
    var targetLibraryId: String
    var operationHash: String
    var status: String
    var envelope: PhoneOperationEnvelope?
    var payloadData: Data?
    var growthEnvelope: PhoneGrowthEnvelope?
    var newSampleFields: NewSampleFields?
    var receipt: PhoneOperationReceipt?
}

enum AnyCodableValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AnyCodableValue])
    case object([String: AnyCodableValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([AnyCodableValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: AnyCodableValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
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

    var jsonObject: Any {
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

protocol PhoneOperationTransport: Sendable {
    func fetchOperations(statuses: [String]) async throws -> [PhonePendingOperation]
    func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws
    /// The bytes of a phone photo the cloud is keeping for this `attachmentAdd` operation (#263).
    func fetchAttachmentData(operationId: String) async throws -> Data
}

struct URLSessionPhoneOperationTransport: PhoneOperationTransport {
    var siteURL: URL = URLSessionPendingSampleTransport.defaultSiteURL
    var token: PhoneAccessToken
    var session: URLSession = .shared
    var isIsolated: @Sendable () -> Bool = { IsolatedLaunch.active != nil }

    private struct ListResponse: Decodable {
        struct Item: Decodable {
            var operationId: String
            var kind: String
            var schemaVersion: Int
            var targetLibraryId: String
            var operationHash: String
            var status: String
            var envelope: PhoneOperationEnvelope?
            var receipt: PhoneOperationReceipt?

            enum CodingKeys: String, CodingKey {
                case operationId = "operation_id"
                case kind
                case schemaVersion = "schema_version"
                case targetLibraryId = "target_library_id"
                case operationHash = "operation_hash"
                case status
                case envelope
                case receipt
            }
        }
        var operations: [Item]
    }

    private struct AckBody: Encodable {
        var operationId: String
        var status: String
        var receipt: PhoneOperationReceipt?

        enum CodingKeys: String, CodingKey {
            case operationId = "operation_id"
            case status
            case receipt
        }
    }

    func fetchOperations(statuses: [String] = ["accepted", "held"]) async throws -> [PhonePendingOperation] {
        var components = URLComponents(url: siteURL.appending(path: "api/desktop/ops"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "status", value: statuses.joined(separator: ","))]
        let data = try await send(url: components.url!, method: "GET", body: nil)
        let decoded: ListResponse
        do {
            decoded = try JSONDecoder().decode(ListResponse.self, from: data)
        } catch {
            throw PhonePickupTransportError.unexpectedResponse("the pending operations list could not be read")
        }
        return decoded.operations.map { item in
            var payloadData: Data?
            var growthEnvelope: PhoneGrowthEnvelope?
            var newSampleFields: NewSampleFields?
            if let env = item.envelope {
                let rawPayload = env.payload.mapValues(\.jsonObject)
                if JSONSerialization.isValidJSONObject(rawPayload),
                   let data = try? JSONSerialization.data(withJSONObject: rawPayload) {
                    payloadData = data
                    growthEnvelope = PhoneGrowthEnvelope.decode(fromFields: data)
                    newSampleFields = try? JSONDecoder().decode(NewSampleFields.self, from: data)
                }
            }
            return PhonePendingOperation(
                operationId: item.operationId,
                kind: item.kind,
                schemaVersion: item.schemaVersion,
                targetLibraryId: item.targetLibraryId,
                operationHash: item.operationHash,
                status: item.status,
                envelope: item.envelope,
                payloadData: payloadData,
                growthEnvelope: growthEnvelope,
                newSampleFields: newSampleFields,
                receipt: item.receipt
            )
        }
    }

    func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws {
        let body = try JSONEncoder().encode(AckBody(operationId: operationId, status: status.rawValue, receipt: receipt))
        _ = try await send(url: siteURL.appending(path: "api/desktop/ops/ack"), method: "POST", body: body)
    }

    func fetchAttachmentData(operationId: String) async throws -> Data {
        var components = URLComponents(url: siteURL.appending(path: "api/desktop/ops/attachment"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "operation_id", value: operationId)]
        return try await send(url: components.url!, method: "GET", body: nil, expectsJSON: false, timeout: 120)
    }

    private func send(url: URL, method: String, body: Data?, expectsJSON: Bool = true, timeout: TimeInterval = 20) async throws -> Data {
        guard !isIsolated() else {
            throw PhonePickupTransportError.isolatedLaunchDisabled
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(token.clientId, forHTTPHeaderField: "CF-Access-Client-Id")
        request.setValue(token.clientSecret, forHTTPHeaderField: "CF-Access-Client-Secret")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw PhonePickupTransportError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw PhonePickupTransportError.unexpectedResponse("no HTTP response")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw PhonePickupTransportError.notAuthorized
        }
        let sameHost = http.url?.host == siteURL.host
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let isExpectedType = expectsJSON ? contentType.contains("json") : contentType.hasPrefix("application/octet-stream")
        guard (200..<300).contains(http.statusCode), sameHost, isExpectedType else {
            if !sameHost { throw PhonePickupTransportError.notAuthorized }
            throw PhonePickupTransportError.unexpectedResponse("status \(http.statusCode)")
        }
        return data
    }
}
