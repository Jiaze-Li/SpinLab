import Foundation
import Testing
@testable import SpinLabApp

/// Phase B step 3: phone New Sample / Add Layer / Edit through the pending queue (AC4/AC5).
@Suite("Phone Growth submissions (phase B)", .serialized)
struct PhoneGrowthSubmissionTests {
    final class Transport: PhoneOperationTransport, @unchecked Sendable {
        var rows: [(id: String, envelope: PhoneGrowthEnvelope, received: Bool)] = []
        var libraryId: String = "lib-test"

        func fetchOperations(statuses: [String]) async throws -> [PhonePendingOperation] {
            rows.filter { !$0.received }.map {
                PhonePendingOperation(
                    operationId: $0.id, kind: $0.envelope.kind.rawValue, schemaVersion: 1,
                    targetLibraryId: libraryId, operationHash: "sha256:\($0.id)", status: "accepted",
                    envelope: nil, growthEnvelope: $0.envelope, newSampleFields: nil, receipt: nil
                )
            }
        }
        func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws {
            guard status == .applied || status == .rejected || status == .discarded else { return }
            if let i = rows.firstIndex(where: { $0.id == operationId }) { rows[i].received = true }
        }
        func fetchAttachmentData(operationId: String) async throws -> Data {
            throw PhonePickupTransportError.unexpectedResponse("no photos in this test")
        }
        var waiting: [String] { rows.filter { !$0.received }.map(\.id) }
    }

    private let choices = NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o")
    private let sro = ["material": "SRO", "growthTemperature": "700", "oxygenPressure": "100 mT", "growthPulseCount": "2000"]

    private func library() throws -> (URL, LibraryStore) {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_PhoneGrowth_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = LibraryStore()
        try store.initializeV2Library(at: root)
        return (root, store)
    }

    private func applier(_ root: URL, _ store: LibraryStore) -> PhoneGrowthApplier {
        PhoneGrowthApplier(rootURL: root, store: store, settings: .default, rules: .builtin, choices: choices)
    }

    private func pickUp(_ t: Transport, _ root: URL, _ store: LibraryStore) async throws -> PhonePickupSummary {
        let libraryId = try LibraryIdentityService.ensureLibraryId(rootURL: root, libraryStore: store)
        t.libraryId = libraryId
        let a = applier(root, store)
        return try await PhoneSamplePickup.pickUpOperations(
            transport: t, rootURL: root, libraryStore: store, libraryId: libraryId, choices: choices,
            applyGrowth: { id, env in a.apply(submissionId: id, envelope: env) },
            create: { _ in .failure(error: .missingLibraryRoot) }
        )
    }

    private func newSample(_ batch: String, extra: Int = 0) -> PhoneGrowthEnvelope {
        PhoneGrowthEnvelope(kind: .newSample, batch: batch, growthType: "pld", growth: sro, substrateTreatment: "", substrateMaterial: "STO",
                            substrateOrientation: "001",
                            extraSubstrates: (0..<extra).map { _ in .init(treatment: "", material: "STO", orientation: "001") })
    }

    private func record(_ root: URL, _ batch: String) throws -> GrowthBatchRecord { try LibraryStore().growth.loadGrowthRecord(batchID: batch, rootURL: root) }

    @Test("A phone New Sample makes the samples and one Growth; a second pickup or a resend duplicates nothing")
    func newSampleOnce() async throws {
        let (root, store) = try library(); defer { try? FileManager.default.removeItem(at: root) }
        let t = Transport()
        t.rows = [("11111111-aaaa", newSample("PN300", extra: 1), false)]
        let first = try await pickUp(t, root, store)
        #expect(first.created == 2 && first.held.isEmpty && t.waiting.isEmpty)
        #expect(try record(root, "PN300").growths.count == 1)
        // Offline resend: the same submission reappears in the queue.
        t.rows[0].received = false
        let again = try await pickUp(t, root, store)
        #expect(again.created == 0 && t.waiting.isEmpty)
        #expect(try record(root, "PN300").growths.count == 1)
        #expect(try store.readOnlyCompleteIndex(rootURL: root).samples.count == 2)
    }

    @Test("Add Layer made against an older tail is held, applied nothing, and applies once after confirmation")
    func addLayerOrderHeld() async throws {
        let (root, store) = try library(); defer { try? FileManager.default.removeItem(at: root) }
        let t = Transport()
        t.rows = [("22222222-aaaa", newSample("PN301", extra: 1), false)]
        _ = try await pickUp(t, root, store)
        let uids = try #require(record(root, "PN301").growths.first?.sampleUIDs)
        let firstGrowth = try record(root, "PN301").growths[0].id
        // A later growth (desktop) already involves sample 1.
        _ = try store.growth.commitGrowthAppend(GrowthAppendSubmission(operationID: "desktop-late", batchID: "PN301", growthTypeID: "sputtering",
            fields: [GrowthRawField("material", "Co")], sampleUIDs: [uids[0]], origin: .interactive, orderCheck: .observedTail(firstGrowth)), rootURL: root)
        let layer = PhoneGrowthEnvelope(kind: .addLayer, batch: "PN301", growthType: "sputtering", growth: ["material": "Au"],
                                        sampleUIDs: uids, observedTail: firstGrowth)
        t.rows.append(("33333333-aaaa", layer, false))
        let summary = try await pickUp(t, root, store)
        #expect(summary.held.count == 1 && t.waiting == ["33333333-aaaa"])
        guard case .orderUncertain = summary.held[0].reason else { Issue.record("\(summary.held[0].reason)"); return }
        #expect(try record(root, "PN301").growths.count == 2)

        let a = applier(root, store)
        guard case .applied = a.apply(submissionId: "33333333-aaaa", envelope: layer, decision: .confirmed) else { Issue.record("confirm"); return }
        guard case .applied = a.apply(submissionId: "33333333-aaaa", envelope: layer, decision: .confirmed) else { Issue.record("replay"); return }
        #expect(try record(root, "PN301").growths.count == 3)
    }

    @Test("A phone Edit based on an old version is held and never overwrites the newer desktop value")
    func staleEditHeld() async throws {
        let (root, store) = try library(); defer { try? FileManager.default.removeItem(at: root) }
        let t = Transport()
        t.rows = [("44444444-aaaa", newSample("PN302"), false)]
        _ = try await pickUp(t, root, store)
        let g = try record(root, "PN302").growths[0]
        // Desktop edits first.
        _ = try store.growth.commitGrowthEdit(GrowthEditSubmission(operationID: "desk", batchID: "PN302", growthID: g.id, basedOnFingerprint: g.fingerprint, growthTypeID: "pld",
            fields: [GrowthRawField("material", "SRO"), GrowthRawField("growthTemperature", "750")], sampleUIDs: g.sampleUIDs, confirmedParticipantChange: false, origin: .interactive), rootURL: root)
        let edit = PhoneGrowthEnvelope(kind: .editGrowth, batch: "PN302", growthType: "pld", growth: ["material": "SRO", "growthTemperature": "720"],
                                       sampleUIDs: g.sampleUIDs, growthId: g.id, basedOnFingerprint: g.fingerprint)
        t.rows.append(("55555555-aaaa", edit, false))
        let summary = try await pickUp(t, root, store)
        guard case .staleEdit = summary.held.first?.reason else { Issue.record("\(summary.held)"); return }
        #expect(try record(root, "PN302").growths[0].parameters["growthTemperature"] == .double(750))
        guard case .applied = applier(root, store).apply(submissionId: "55555555-aaaa", envelope: edit, decision: .confirmed) else { Issue.record("confirm"); return }
        #expect(try record(root, "PN302").growths[0].parameters["growthTemperature"] == .double(720))
    }

    @Test("Targets that are gone or in Trash are held as not applicable; wrong UIDs write nothing")
    func invalidTargets() async throws {
        let (root, store) = try library(); defer { try? FileManager.default.removeItem(at: root) }
        let t = Transport()
        t.rows = [("66666666-aaaa", newSample("PN303"), false)]
        _ = try await pickUp(t, root, store)
        let uid = try #require(record(root, "PN303").growths.first?.sampleUIDs.first)
        let tail = try record(root, "PN303").growths[0].id
        let wrong = PhoneGrowthEnvelope(kind: .addLayer, batch: "PN303", growthType: "sputtering", growth: ["material": "Co"],
                                        sampleUIDs: ["smp_doesnotexist"], observedTail: tail)
        // Trash the real sample.
        let sampleJSON = root.appending(path: "records/samples/\(uid)/sample.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sampleJSON)) as? [String: Any])
        object["deletedAt"] = ISO8601DateFormatter().string(from: Date())
        try JSONSerialization.data(withJSONObject: object).write(to: sampleJSON)
        let trashed = PhoneGrowthEnvelope(kind: .addLayer, batch: "PN303", growthType: "sputtering", growth: ["material": "Co"], sampleUIDs: [uid], observedTail: tail)
        t.rows += [("77777777-aaaa", wrong, false), ("88888888-aaaa", trashed, false)]
        let summary = try await pickUp(t, root, store)
        #expect(summary.held.count == 2 && summary.held.allSatisfy { !$0.reason.isConfirmable })
        #expect(try record(root, "PN303").growths.count == 1)
    }

    @Test("Invalid phone growth input is held with the reason and nothing is created")
    func invalidInput() async throws {
        let (root, store) = try library(); defer { try? FileManager.default.removeItem(at: root) }
        var env = newSample("PN304"); env.growth["growthTemperature"] = "hot"
        let t = Transport(); t.rows = [("99999999-aaaa", env, false)]
        let summary = try await pickUp(t, root, store)
        #expect(summary.held.count == 1 && t.waiting == ["99999999-aaaa"])
        #expect(try store.readOnlyCompleteIndex(rootURL: root).samples.isEmpty)
    }

    @Test("A Growth submission against a V1 Library is held waiting, not guessed")
    func v1LibraryWaits() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_PhoneGrowthV1_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore()
        store.ensureRoot(at: root)
        let libraryId = try LibraryIdentityService.ensureLibraryId(rootURL: root, libraryStore: store)
        let t = Transport()
        t.libraryId = libraryId
        t.rows = [("aaaaaaaa-1111", newSample("PN305"), false)]
        let summary = try await PhoneSamplePickup.pickUpOperations(
            transport: t, rootURL: root, libraryStore: store, libraryId: libraryId, choices: choices,
            create: { _ in .failure(error: .missingLibraryRoot) }
        )
        #expect(summary.held.count == 1 && t.waiting == ["aaaaaaaa-1111"])
    }
}
