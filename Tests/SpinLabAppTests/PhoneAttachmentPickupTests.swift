import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// #263 phase B: phone photos arrive as `attachmentAdd` operations and go through the same intake table,
/// journal and acknowledgement as every other kind. The cloud keeps the bytes until `applied` is acknowledged.
@Suite("Phone photo pickup through the shared operation intake (#263)", .serialized, .isolatedWriteLease, .rulesGlobalState)
struct PhoneAttachmentPickupTests {
    typealias T = AssetTestSupport

    private actor PhotoTransport: PhoneOperationTransport {
        var ops: [PhonePendingOperation]
        var photos: [String: Data]
        var downloads = 0
        var failAck = false
        var acks: [(id: String, status: PhoneOperationAckStatus, code: String?)] = []

        init(ops: [PhonePendingOperation], photos: [String: Data]) {
            self.ops = ops
            self.photos = photos
        }

        func setFailAck(_ value: Bool) { failAck = value }
        func setPhoto(_ id: String, _ data: Data?) { photos[id] = data }

        func fetchOperations(statuses: [String]) async throws -> [PhonePendingOperation] {
            ops.filter { statuses.contains($0.status) }
        }

        func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws {
            if failAck { throw PhonePickupTransportError.network("simulated drop before ACK") }
            acks.append((operationId, status, receipt?.reasonCode))
            if let index = ops.firstIndex(where: { $0.operationId == operationId }) {
                ops[index].status = status.rawValue
                ops[index].receipt = receipt
            }
        }

        func fetchAttachmentData(operationId: String) async throws -> Data {
            downloads += 1
            guard let data = photos[operationId] else { throw PhonePickupTransportError.unexpectedResponse("status 404") }
            return data
        }
    }

    private static let choices = NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o")

    private func scenario() throws -> (T.Scenario, String) {
        let s = try T.makeScenario()
        LibraryWriteLease.shared.acquire(rootURL: s.root)
        return (s, try LibraryIdentityService.ensureLibraryId(rootURL: s.root, libraryStore: s.store))
    }

    private func photoOp(
        _ id: String, libraryId: String, sampleUID: String, data: Data, kind: String = PhoneAttachmentApplier.kind,
        hash: String = "sha256:p1", name: String = "IMG_0042.HEIC"
    ) -> PhonePendingOperation {
        let envelope = PhoneOperationEnvelope(
            operationId: id, kind: kind, schemaVersion: 1, targetLibraryId: libraryId,
            target: ["sample_uid": .string(sampleUID)], baseline: nil,
            payload: [
                "sha256": .string(AssetHashing.sha256Hex(data)), "byte_size": .number(Double(data.count)),
                "original_filename": .string(name), "caption": .string("edge, after anneal")
            ],
            operationHash: hash, clientCreatedAt: nil
        )
        return PhonePendingOperation(
            operationId: id, kind: kind, schemaVersion: 1, targetLibraryId: libraryId, operationHash: hash,
            status: "accepted", envelope: envelope, payloadData: nil, growthEnvelope: nil, newSampleFields: nil, receipt: nil
        )
    }

    private func pickUp(_ s: T.Scenario, _ libraryId: String, _ transport: PhotoTransport) async throws -> PhonePickupSummary {
        try await PhoneSamplePickup.pickUpOperations(
            transport: transport, rootURL: s.root, libraryStore: s.store, libraryId: libraryId, choices: Self.choices,
            create: { _ in
                Issue.record("photos never create Samples")
                return .failure(error: .invalidInput("unused"))
            }
        )
    }

    private func photos(_ s: T.Scenario, _ uid: String) throws -> [SampleAttachment] {
        try SampleAttachmentService(assets: s.service).list(sampleUID: uid, includeTrashed: true, rootURL: s.root)
    }

    @Test("A phone photo is filed byte for byte under its Sample, journaled, then acknowledged applied")
    func filedThenAcked() async throws {
        let (s, libId) = try scenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let bytes = SampleAttachmentTests.heic()
        let transport = PhotoTransport(ops: [photoOp("op-photo-1", libraryId: libId, sampleUID: s.uidA, data: bytes)], photos: ["op-photo-1": bytes])

        let summary = try await pickUp(s, libId, transport)
        #expect(!summary.hasProblems)
        let filed = try photos(s, s.uidA)
        #expect(filed.count == 1 && filed[0].origin == "phone" && filed[0].caption == "edge, after anneal")
        #expect(filed[0].originalFilename == "IMG_0042.HEIC")
        #expect(try SampleAttachmentService(assets: s.service).readData(attachmentID: filed[0].id, rootURL: s.root) == bytes)
        #expect(try PhoneOpsJournal.load(rootURL: s.root).entries["op-photo-1"]?.status == "applied")
        let acks = await transport.acks
        #expect(acks.map { $0.status } == [.applied])
    }

    @Test("A lost ACK and repeated pickups never file the photo twice or download it again")
    func repeatsAreIdempotent() async throws {
        let (s, libId) = try scenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let bytes = SampleAttachmentTests.jpeg(3, size: 2048)
        let op = photoOp("op-photo-2", libraryId: libId, sampleUID: s.uidA, data: bytes)
        let transport = PhotoTransport(ops: [op], photos: [op.operationId: bytes])
        await transport.setFailAck(true)

        let first = try await pickUp(s, libId, transport)
        #expect(first.markFailures == 1 && first.failed.isEmpty)
        #expect(try photos(s, s.uidA).count == 1)

        await transport.setFailAck(false)
        _ = try await pickUp(s, libId, transport)
        #expect(try photos(s, s.uidA).count == 1)
        #expect(await transport.downloads == 1, "the journal answers the repeat")
        #expect(await transport.acks.map { $0.status } == [.applied])
        #expect(try PhoneOpsJournal.load(rootURL: s.root).entries[op.operationId]?.cloudAckedAt != nil)
    }

    @Test("A crash after filing but before the journal finds the photo already filed, without a new download")
    func crashBeforeJournal() async throws {
        let (s, libId) = try scenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let bytes = SampleAttachmentTests.jpeg(4)
        let op = photoOp("op-photo-3", libraryId: libId, sampleUID: s.uidA, data: bytes)
        // The photo was filed by an earlier run that stopped before writing the journal.
        _ = try SampleAttachmentService(assets: s.service).add(
            SampleAttachmentRequest(sampleUID: s.uidA, data: bytes, originalFilename: "IMG_0042.HEIC", caption: "edge, after anneal",
                                    takenAt: nil, originOperationID: op.operationId),
            operationID: PhoneAttachmentApplier.assetOperationID(op.operationId), rootURL: s.root
        )
        let transport = PhotoTransport(ops: [op], photos: [:])
        let summary = try await pickUp(s, libId, transport)
        #expect(!summary.hasProblems)
        #expect(await transport.downloads == 0)
        #expect(try photos(s, s.uidA).count == 1)
        #expect(await transport.acks.map { $0.status } == [.applied])
    }

    @Test("A photo for a trashed Sample waits visibly and is filed once the Sample is restored")
    func trashedSampleHolds() async throws {
        let (s, libId) = try scenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let bytes = SampleAttachmentTests.jpeg(5)
        let trashed = try s.store.moveSampleToTrash(sample: s.sampleA, rootURL: s.root)
        let op = photoOp("op-photo-4", libraryId: libId, sampleUID: s.uidA, data: bytes)
        let transport = PhotoTransport(ops: [op], photos: [op.operationId: bytes])

        let held = try await pickUp(s, libId, transport)
        #expect(held.held.count == 1 && held.held[0].photoDetail?.sampleUID == s.uidA && !held.held[0].reason.isConfirmable)
        #expect(await transport.downloads == 0, "nothing is downloaded for a Sample that cannot take it")
        #expect(await transport.acks.map { $0.status } == [.held])
        #expect(try PhoneOpsJournal.load(rootURL: s.root).entries[op.operationId] == nil, "held is not terminal")

        _ = try s.store.restoreSampleFromTrash(sample: trashed, rootURL: s.root)
        let later = try await pickUp(s, libId, transport)
        #expect(later.held.isEmpty)
        #expect(try photos(s, s.uidA).count == 1)
        #expect(await transport.acks.map { $0.status } == [.held, .applied])
    }

    @Test("A failed or mismatched download stays waiting and is reported; content that is not a photo is rejected")
    func failuresAreVisible() async throws {
        let (s, libId) = try scenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let bytes = SampleAttachmentTests.jpeg(6)
        let missing = photoOp("op-photo-5", libraryId: libId, sampleUID: s.uidA, data: bytes)
        let tampered = photoOp("op-photo-6", libraryId: libId, sampleUID: s.uidA, data: bytes)
        let pdf = Data("%PDF-1.7 not a photo".utf8)
        let notPhoto = photoOp("op-photo-7", libraryId: libId, sampleUID: s.uidA, data: pdf)
        let transport = PhotoTransport(
            ops: [missing, tampered, notPhoto],
            photos: [tampered.operationId: SampleAttachmentTests.jpeg(9), notPhoto.operationId: pdf]
        )

        let summary = try await pickUp(s, libId, transport)
        #expect(summary.failed.count == 2)
        #expect(summary.rejected.count == 1)
        #expect(try photos(s, s.uidA).isEmpty)
        let acks = await transport.acks
        #expect(acks.count == 1 && acks[0].id == notPhoto.operationId && acks[0].status == .rejected && acks[0].code == "invalid_photo")
        let journal = try PhoneOpsJournal.load(rootURL: s.root)
        #expect(journal.entries[missing.operationId] == nil && journal.entries[tampered.operationId] == nil)
        #expect(journal.entries[notPhoto.operationId]?.status == "rejected")

        // The bytes show up later: the waiting operation is filed then.
        await transport.setPhoto(missing.operationId, bytes)
        _ = try await pickUp(s, libId, transport)
        #expect(try photos(s, s.uidA).count == 1)
    }

    @Test("A kind this Desktop does not know is held visibly and acknowledged, never skipped")
    func unknownKindHeld() async throws {
        let (s, libId) = try scenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let op = photoOp("op-future-1", libraryId: libId, sampleUID: s.uidA, data: Data([1]), kind: "growthPhotoSet")
        let transport = PhotoTransport(ops: [op], photos: [:])

        let summary = try await pickUp(s, libId, transport)
        #expect(summary.held.count == 1 && summary.held[0].envelope == nil)
        #expect(await transport.acks.map { $0.code } == ["unsupported_kind"])
        #expect(try PhoneOpsJournal.load(rootURL: s.root).entries[op.operationId] == nil)

        // Already held with the same code: not acknowledged again on every pickup.
        _ = try await pickUp(s, libId, transport)
        #expect(await transport.acks.count == 1)
    }
}
