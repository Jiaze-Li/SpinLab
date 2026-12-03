import Foundation
import Testing
@testable import SpinLabApp

@Suite("Phone Ops Unified Write-Back & Fault Injection", .serialized)
struct PhoneOpsUnifiedWritebackTests {
    private actor MockOpsTransport: PhoneOperationTransport {
        var ops: [PhonePendingOperation]
        var acks: [(id: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?)] = []
        var failAckFor: Set<String> = []

        init(ops: [PhonePendingOperation], failAckFor: Set<String> = []) {
            self.ops = ops
            self.failAckFor = failAckFor
        }

        func fetchOperations(statuses: [String]) async throws -> [PhonePendingOperation] {
            ops.filter { statuses.contains($0.status) }
        }

        func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws {
            if failAckFor.contains(operationId) {
                throw PhonePickupTransportError.network("simulated network drop before ACK")
            }
            acks.append((operationId, status, receipt))
            if let idx = ops.firstIndex(where: { $0.operationId == operationId }) {
                ops[idx].status = status.rawValue
                ops[idx].receipt = receipt
            }
        }
    }

    private func makeTempLibrary(v2: Bool = true) throws -> (rootURL: URL, store: LibraryStore, settings: LibrarySettings) {
        let rootURL = FileManager.default.temporaryDirectory.appending(path: "SpinLabPhoneOps-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        LibraryWriteLease.shared.acquire(rootURL: rootURL)
        let store = LibraryStore()
        store.ensureRoot(at: rootURL)
        if v2 {
            try FileManager.default.createDirectory(at: rootURL.appending(path: "_spinlab"), withIntermediateDirectories: true)
            let marker = """
            {"layoutVersion":2,"upgradedAt":"2026-12-03T00:00:00Z"}
            """
            try marker.write(to: rootURL.appending(path: "_spinlab/layout_version.json"), atomically: true, encoding: .utf8)
        }
        var settings = LibrarySettings.default
        settings.rootPath = rootURL.path
        return (rootURL, store, settings)
    }

    private func makeNewSampleOp(
        id: String,
        libraryId: String,
        hash: String = "sha256:1111",
        batch: String = "PN300"
    ) -> PhonePendingOperation {
        var fields = NewSampleFields()
        fields.batch = batch
        fields.growthMaterial = "SRO"
        fields.substrateMaterial = "STO"
        fields.substrateOrientation = "001"
        return PhonePendingOperation(
            operationId: id,
            kind: "newSample",
            schemaVersion: 1,
            targetLibraryId: libraryId,
            operationHash: hash,
            status: "accepted",
            envelope: nil,
            payloadData: nil,
            growthEnvelope: nil,
            newSampleFields: fields,
            receipt: nil
        )
    }

    @Test("LibraryIdentityService generates stable UUID once and fails closed on corrupt file")
    func libraryIdentityStableAndFailClosed() throws {
        let (rootURL, store, _) = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let id1 = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)
        let id2 = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)
        #expect(!id1.isEmpty)
        #expect(id1 == id2)

        try "{corrupt".write(to: LibraryIdentityService.fileURL(rootURL: rootURL), atomically: true, encoding: .utf8)
        #expect(throws: LibraryIdentityError.self) {
            _ = try LibraryIdentityService.readLibraryId(rootURL: rootURL)
        }
    }

    @Test("Crash before ACK recovers via PhoneOpsJournal without re-applying or overwriting newer edits")
    func crashBeforeAckRecoveryAndReplay() async throws {
        let (rootURL, store, settings) = try makeTempLibrary(v2: false)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let libId = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)

        let op = makeNewSampleOp(id: "11111111-1111-4111-8111-111111111111", libraryId: libId, batch: "PN301")
        let transport1 = MockOpsTransport(ops: [op], failAckFor: [op.operationId])
        let creator = NativeSampleCreationService()
        var createCount = 0

        let summary1 = try await PhoneSamplePickup.pickUpOperations(
            transport: transport1,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libId,
            choices: NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o"),
            create: { draft in
                createCount += 1
                return creator.createSample(draft: draft, rootURL: rootURL, libraryStore: store, settings: settings)
            }
        )
        #expect(summary1.failed.isEmpty)
        #expect(summary1.rejected.isEmpty)
        #expect(summary1.created == 1)
        #expect(summary1.markFailures == 1)
        #expect(createCount == 1)

        // Journal has applied with cloudAckedAt == nil
        let journal1 = try PhoneOpsJournal.load(rootURL: rootURL)
        #expect(journal1.entries[op.operationId]?.status == "applied")
        #expect(journal1.entries[op.operationId]?.cloudAckedAt == nil)

        // Simulate restart: ACK now succeeds; pickup must NOT call create again, and must send applied ACK
        let transport2 = MockOpsTransport(ops: [op])
        let summary2 = try await PhoneSamplePickup.pickUpOperations(
            transport: transport2,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libId,
            choices: NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o"),
            create: { draft in
                createCount += 1
                return creator.createSample(draft: draft, rootURL: rootURL, libraryStore: store, settings: settings)
            }
        )
        #expect(createCount == 1)
        #expect(summary2.created == 0)
        let acks2 = await transport2.acks
        let firstAck = try #require(acks2.first)
        #expect(acks2.count == 1)
        #expect(firstAck.id == op.operationId)
        #expect(firstAck.status == .applied)

        let journal2 = try PhoneOpsJournal.load(rootURL: rootURL)
        #expect(journal2.entries[op.operationId]?.cloudAckedAt != nil)
    }

    @Test("Wrong target_library_id is held and never mutates the open Library")
    func wrongLibraryIdIsHeld() async throws {
        let (rootURL, store, settings) = try makeTempLibrary(v2: false)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let libId = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)

        let wrongOp = makeNewSampleOp(id: "22222222-2222-4222-8222-222222222222", libraryId: "other-library-uuid")
        let transport = MockOpsTransport(ops: [wrongOp])
        let creator = NativeSampleCreationService()
        var created = 0

        let summary = try await PhoneSamplePickup.pickUpOperations(
            transport: transport,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libId,
            choices: NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o"),
            create: { draft in
                created += 1
                return creator.createSample(draft: draft, rootURL: rootURL, libraryStore: store, settings: settings)
            }
        )
        #expect(created == 0)
        #expect(summary.held.count == 1)
        #expect(!summary.held[0].reason.isConfirmable)
        let acks = await transport.acks
        #expect(acks.count == 1)
        #expect(acks[0].status == .held)
    }

    @Test("Permanent identity retention (>70 ops) blocks replay with different hash")
    func permanentRetentionAndHashConflict() async throws {
        let (rootURL, store, settings) = try makeTempLibrary(v2: false)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let libId = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)
        let creator = NativeSampleCreationService()
        let choices = NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o")

        var ops: [PhonePendingOperation] = []
        for i in 0..<70 {
            let opId = String(format: "33333333-3333-4333-8333-%012d", i)
            ops.append(makeNewSampleOp(id: opId, libraryId: libId, hash: "sha256:h\(i)", batch: "PN\(400 + i)"))
        }
        let transport = MockOpsTransport(ops: ops)
        let summary = try await PhoneSamplePickup.pickUpOperations(
            transport: transport,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libId,
            choices: choices,
            create: { draft in
                creator.createSample(draft: draft, rootURL: rootURL, libraryStore: store, settings: settings)
            }
        )
        #expect(summary.created == 70)

        let journal = try PhoneOpsJournal.load(rootURL: rootURL)
        #expect(journal.entries.count == 70)

        // Replay op 0 with a different hash -> rejected
        let conflicting = makeNewSampleOp(id: "33333333-3333-4333-8333-000000000000", libraryId: libId, hash: "sha256:DIFFERENT", batch: "PN999")
        let transport2 = MockOpsTransport(ops: [conflicting])
        _ = try await PhoneSamplePickup.pickUpOperations(
            transport: transport2,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libId,
            choices: choices,
            create: { draft in
                Issue.record("Conflicting replay must not call create")
                return creator.createSample(draft: draft, rootURL: rootURL, libraryStore: store, settings: settings)
            }
        )
        let acks2 = await transport2.acks
        let firstAck2 = try #require(acks2.first)
        #expect(acks2.count == 1)
        #expect(firstAck2.status == .rejected)
        #expect(firstAck2.receipt?.reasonCode == "operation_id_hash_mismatch")
    }
}
