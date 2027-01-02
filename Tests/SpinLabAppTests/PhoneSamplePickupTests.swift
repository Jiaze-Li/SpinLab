import Foundation
import Testing
@testable import SpinLabApp

@Suite("Phone Sample Pickup", .serialized)
struct PhoneSamplePickupTests {
    @Test("Phone fields that leave out unfilled keys still decode; a wrongly typed number does not")
    func lenientDecoding() throws {
        let ok = Data(#"{"batch":"PN1","growthMaterial":"SRO","substrateMaterial":"STO","substrateOrientation":"001","temperature":700}"#.utf8)
        let decoded = try JSONDecoder().decode(NewSampleFields.self, from: ok)
        #expect(decoded.batch == "PN1")
        #expect(decoded.temperature == 700)
        #expect(decoded.frequency == nil)
        let bad = Data(#"{"batch":"PN1","temperature":"hot"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(NewSampleFields.self, from: bad) }
    }
}

@MainActor
@Suite("Phone Sample Pickup Token", .serialized, .rulesGlobalState)
struct PhoneSamplePickupTokenTests {
    struct NoToken: PhoneAccessTokenProviding { func token() -> PhoneAccessToken? { nil } }
    struct MustNotBeUsed: PhoneOperationTransport {
        func fetchOperations(statuses: [String]) async throws -> [PhonePendingOperation] {
            Issue.record("transport used without a token")
            return []
        }
        func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws {}
        func fetchAttachmentData(operationId: String) async throws -> Data {
            throw PhonePickupTransportError.unexpectedResponse("unused")
        }
    }

    @Test("Without a token nothing is collected and a manual refresh says why")
    func missingTokenIsExplained() {
        let state = SpinLabAppState()
        state.library.librarySettings.rootPath = FileManager.default.temporaryDirectory.path
        state.library.libraryDrawerMessage = nil
        state.pickUpPhoneSamples(manual: false, tokenProvider: NoToken(), makeOpsTransport: { _ in MustNotBeUsed() })
        #expect(state.library.libraryDrawerMessage == nil)
        state.pickUpPhoneSamples(manual: true, tokenProvider: NoToken(), makeOpsTransport: { _ in MustNotBeUsed() })
        #expect(state.library.libraryDrawerMessage?.contains("token is not set up") == true)
    }
}
