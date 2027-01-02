import Foundation
import Testing
@testable import SpinLabApp

/// Payloads captured verbatim from the real phone pages (new-sample.html / growth.html) in a mobile-sized
/// browser during GUI acceptance: the desktop must decode them as the kind they claim, and a New Sample
/// payload must apply end to end.
@Suite("Phone page payloads decode on the desktop (phase B)", .serialized)
struct PhoneBrowserPayloadTests {
    private let newSampleJSON = #"{"kind":"newSample","growthContract":2,"batch":"PN820","growthType":"pld","growth":{"material":"SRO","growthTemperature":"700","oxygenPressure":"100 mT","growthPulseCount":"2000"},"rulesVersion":"growth-tags-1+e8170b968f98","substrateTreatment":"","substrateMaterial":"STO","substrateOrientation":"001","purpose":"","note":"","growthMaterial":"SRO","extraSubstrates":[{"treatment":"","material":"NGO","orientation":"110"}]}"#
    private let addLayerJSON = #"{"kind":"addLayer","growthContract":2,"batch":"PN810","growthType":"pld","growth":{"material":"LSMO","growthTemperature":"800","oxygenPressure":"0.2 Torr","growthPulseCount":"500"},"rulesVersion":"growth-tags-1+e8170b968f98","sampleUIDs":["smp_454c8078-a4d4-44e8-867d-c9927b3335a1"],"growthMaterial":"LSMO","substrateMaterial":"-","substrateOrientation":"-","observedTail":"grw_51e49841b7581400d04a8eb7"}"#
    private let editJSON = #"{"kind":"editGrowth","growthContract":2,"batch":"PN801","growthType":"pld","growth":{"material":"LSMO","growthTemperature":"815","oxygenPressure":"500","growthPulseCount":"1200"},"rulesVersion":"growth-tags-1+e8170b968f98","sampleUIDs":["smp_6f10d25f-f195-4b7c-81b2-79922d4cd838","smp_599a0eef-69bc-4399-857f-ae85772f4c53"],"growthMaterial":"LSMO","substrateMaterial":"-","substrateOrientation":"-","growthId":"grw_6f142aaff65798b85e3a0461","basedOnFingerprint":"599b9323a7c5344afb3f075aac69273de9cedc04077efbeab276ada564ba5a63"}"#

    final class OpsTransport: PhoneOperationTransport, @unchecked Sendable {
        var op: PhonePendingOperation
        var acked: PhoneOperationAckStatus?
        init(_ op: PhonePendingOperation) { self.op = op }
        func fetchOperations(statuses: [String]) async throws -> [PhonePendingOperation] {
            acked == nil && statuses.contains(op.status) ? [op] : []
        }
        func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws {
            acked = status
            op.status = status.rawValue
            op.receipt = receipt
        }
        func fetchAttachmentData(operationId: String) async throws -> Data {
            throw PhonePickupTransportError.unexpectedResponse("no photos in this test")
        }
    }

    @Test("Add Layer and Edit payloads decode with their identifying fields")
    func decodesAddLayerAndEdit() throws {
        let add = try #require(PhoneGrowthEnvelope.decode(fromFields: Data(addLayerJSON.utf8)))
        #expect(add.kind == .addLayer && add.batch == "PN810" && add.observedTail == "grw_51e49841b7581400d04a8eb7")
        #expect(add.sampleUIDs?.count == 1 && add.growth["oxygenPressure"] == "0.2 Torr")
        let edit = try #require(PhoneGrowthEnvelope.decode(fromFields: Data(editJSON.utf8)))
        #expect(edit.kind == .editGrowth && edit.growthId == "grw_6f142aaff65798b85e3a0461" && edit.basedOnFingerprint?.hasPrefix("599b93") == true)
        #expect(edit.sampleUIDs?.count == 2)
    }

    @Test("A New Sample payload from the phone page applies: two substrates, one shared Growth")
    func appliesNewSample() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_PhonePayload_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore()
        try store.initializeV2Library(at: root)
        let libraryId = try LibraryIdentityService.ensureLibraryId(rootURL: root, libraryStore: store)
        let envelope = try #require(PhoneGrowthEnvelope.decode(fromFields: Data(newSampleJSON.utf8)))
        #expect(envelope.kind == .newSample && envelope.extraSubstrates?.count == 1)
        let choices = NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO", "NGO"], orientations: ["001", "110"], defaultTreatment: "o")
        let applier = PhoneGrowthApplier(rootURL: root, store: store, settings: .default, rules: .builtin, choices: choices)
        let op = PhonePendingOperation(
            operationId: "11111111-bbbb", kind: "newSample", schemaVersion: 1, targetLibraryId: libraryId,
            operationHash: "sha256:11111111-bbbb", status: "accepted", envelope: nil, growthEnvelope: envelope,
            newSampleFields: nil, receipt: nil
        )
        let transport = OpsTransport(op)
        let summary = try await PhoneSamplePickup.pickUpOperations(
            transport: transport, rootURL: root, libraryStore: store, libraryId: libraryId, choices: choices,
            applyGrowth: { id, env in applier.apply(submissionId: id, envelope: env) },
            create: { _ in .failure(error: .missingLibraryRoot) }
        )
        #expect(summary.created == 2 && summary.held.isEmpty && transport.acked == .applied)
        let record = try LibraryStore().growth.loadGrowthRecord(batchID: "PN820", rootURL: root)
        #expect(record.growths.count == 1 && record.growths[0].sampleUIDs.count == 2)
        #expect(record.growths[0].parameters["oxygenPressure"] == .double(100))
    }
}
