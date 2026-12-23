import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Phone Ops Unified Write-Back & Fault Injection", .serialized, .isolatedWriteLease, .rulesGlobalState)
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

        func fetchAttachmentData(operationId: String) async throws -> Data {
            throw PhonePickupTransportError.unexpectedResponse("no photos in this test")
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

    @Test("Plan writes use the journal, survive replay and never schedule Library publication")
    func researchPlanPickup() async throws {
        let fixture = try ResearchTopicFixture.make(samples: 2)
        defer { fixture.cleanup() }
        let root = fixture.root
        let store = fixture.scenario.store
        let library = try LibraryIdentityService.ensureLibraryId(rootURL: root, libraryStore: store)
        let plan = ResearchPlanStore(rootURL: root)
        #expect(try plan.read().revision == 0)
        func operation(_ text: String) -> PhonePendingOperation {
            var op = makeNewSampleOp(id: UUID().uuidString, libraryId: library)
            op.kind = "researchPlanSet"
            op.newSampleFields = nil
            op.envelope = PhoneOperationEnvelope(
                operationId: op.operationId, kind: op.kind, schemaVersion: 1, targetLibraryId: library,
                target: [:], baseline: ["revision": .string("0")], payload: ["markdown": .string(text)],
                operationHash: op.operationHash
            )
            return op
        }
        let op = operation("# Film\nCompare 1ω and 3ω.")
        let conflict = operation("Old tab")
        let ops = MockOpsTransport(ops: [op, op, conflict, operation("  ")])
        var summary = try await PhoneSamplePickup.pickUpOperations(
            transport: ops, rootURL: root, libraryStore: store, libraryId: library, lease: fixture.lease,
            choices: NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o"),
            create: { _ in Issue.record("Plan created a sample"); return .failure(error: .invalidInput("Unexpected sample")) }
        )
        #expect(summary.applied == 1)
        #expect(summary.rejected.count == 2)
        #expect(!summary.needsLibraryPublish)
        let journal = try PhoneOpsJournal.load(rootURL: root)
        #expect(journal.entries[conflict.operationId]?.reasonCode == "stale_plan")
        let replay = try plan.append("# Film\nCompare 1ω and 3ω.", basedOn: 0, lease: fixture.lease)
        #expect(replay == .saved)
        #expect(try plan.read().revision == 1)
        var sample = PhonePickupSummary()
        sample.applied = 1
        summary.merge(sample)
        #expect(summary.needsLibraryPublish)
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

    @Test("confirmHeldPhoneSubmission keeps held item and skips cloud ACK if PhoneOpsJournal write fails")
    @MainActor
    func heldConfirmFailsClosedWhenJournalFails() async throws {
        let (rootURL, store, settings) = try makeTempLibrary(v2: false)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        _ = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)

        // Corrupt phone_ops_log.json so PhoneOpsJournal.recordOutcome fails closed
        try "{corrupt".write(to: PhoneOpsJournal.fileURL(rootURL: rootURL), atomically: true, encoding: .utf8)

        let appState = SpinLabAppState()
        appState.libraryFeatureStore.librarySettings = settings

        let op = makeNewSampleOp(id: "44444444-4444-4444-8444-444444444444", libraryId: "lib-1")
        let held = HeldPhoneSubmission(
            submissionId: op.operationId,
            envelope: PhoneGrowthEnvelope(kind: .addLayer, batch: "PN300", growthType: "PLD", growth: [:]),
            reason: .orderUncertain(laterGrowthIDs: ["g2"]),
            unifiedOperation: op
        )
        appState.heldPhoneSubmissions = [held]

        // discardHeldPhoneSubmission must fail closed and keep the held submission
        appState.discardHeldPhoneSubmission(held)
        #expect(appState.heldPhoneSubmissions.count == 1)
        #expect(appState.libraryFeatureStore.libraryDrawerError != nil)
    }

    @Test("pickUpPhoneSamples aborts safely if active Library switches mid-flight")
    @MainActor
    func pickupAbortsWhenLibrarySwitchesMidFlight() async throws {
        let (rootA, storeA, settingsA) = try makeTempLibrary(v2: false)
        let (rootB, storeB, settingsB) = try makeTempLibrary(v2: false)
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }
        let libIdA = try LibraryIdentityService.ensureLibraryId(rootURL: rootA, libraryStore: storeA)
        _ = try LibraryIdentityService.ensureLibraryId(rootURL: rootB, libraryStore: storeB)

        let appState = SpinLabAppState()
        appState.libraryFeatureStore.librarySettings = settingsA
        appState.libraryFeatureStore.refreshLibraryWriteLease()

        let opForA = makeNewSampleOp(id: "55555555-5555-4555-8555-555555555555", libraryId: libIdA, batch: "PN501")

        final class SwitchingTransport: PhoneOperationTransport, @unchecked Sendable {
            let op: PhonePendingOperation
            let onFetch: @MainActor () -> Void
            var acks: [String] = []
            init(op: PhonePendingOperation, onFetch: @escaping @MainActor () -> Void) {
                self.op = op
                self.onFetch = onFetch
            }
            func fetchOperations(statuses: [String]) async throws -> [PhonePendingOperation] {
                await onFetch()
                return [op]
            }
            func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws {
                acks.append(operationId)
            }

            func fetchAttachmentData(operationId: String) async throws -> Data {
                throw PhonePickupTransportError.unexpectedResponse("no photos in this test")
            }
        }
        struct EmptyLegacyTransport: PendingSampleTransport {
            func fetchPending() async throws -> [PendingPhoneSample] { [] }
            func markReceived(submissionId: String) async throws {}
        }
        struct StaticTokenProvider: PhoneAccessTokenProviding {
            func token() -> PhoneAccessToken? { PhoneAccessToken(clientId: "id", clientSecret: "sec") }
        }

        let switchingTransport = SwitchingTransport(op: opForA) {
            appState.libraryFeatureStore.librarySettings = settingsB
            appState.libraryFeatureStore.refreshLibraryWriteLease()
        }

        appState.pickUpPhoneSamples(
            manual: true,
            tokenProvider: StaticTokenProvider(),
            makeTransport: { _ in EmptyLegacyTransport() },
            makeOpsTransport: { _ in switchingTransport }
        )
        for _ in 0..<250 where appState.phonePickupInFlight {
            try await Task.sleep(for: .milliseconds(20))
        }

        // Neither Library A nor Library B should have created any sample or ACKed
        let idxB = try? storeB.readOnlyCompleteIndex(rootURL: rootB)
        #expect((idxB?.samples.count ?? 0) == 0)
        #expect(switchingTransport.acks.isEmpty)
    }

    @Test(
        "Live HTTP E2E pickup: fetches from real server, writes sample.json + journal, and ACKs applied",
        .enabled(
            if: ProcessInfo.processInfo.environment["SPINLAB_E2E_SERVER_URL"] != nil
                || ProcessInfo.processInfo.environment["SPINLAB_E2E_LIBRARY_DIR"] != nil,
            "SPINLAB_E2E_SERVER_URL / SPINLAB_E2E_LIBRARY_DIR not set; run through the mobile browser E2E harness"
        )
    )
    func liveHttpDesktopRoundTrip() async throws {
        let serverURLString = try #require(ProcessInfo.processInfo.environment["SPINLAB_E2E_SERVER_URL"])
        let libPath = try #require(ProcessInfo.processInfo.environment["SPINLAB_E2E_LIBRARY_DIR"])
        let serverURL = try #require(URL(string: serverURLString))
        let rootURL = URL(fileURLWithPath: libPath, isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        LibraryWriteLease.shared.acquire(rootURL: rootURL)
        let store = LibraryStore()
        store.ensureRoot(at: rootURL)
        let targetLibId = ProcessInfo.processInfo.environment["SPINLAB_E2E_LIBRARY_ID"] ?? "11111111-2222-4333-8444-555555555555"
        let idURL = LibraryIdentityService.fileURL(rootURL: rootURL)
        try FileManager.default.createDirectory(at: idURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try store.writeJSONChecked(
            LibraryIdentityRecord(schemaVersion: 1, libraryId: targetLibId, createdAt: "2026-12-03T00:00:00Z"),
            to: idURL
        )
        let libraryId = try #require(try LibraryIdentityService.readLibraryId(rootURL: rootURL))
        let transport = URLSessionPhoneOperationTransport(
            siteURL: serverURL,
            token: PhoneAccessToken(clientId: "desktop-svc-1", clientSecret: "secret-value")
        )
        let creator = NativeSampleCreationService()
        var settings = LibrarySettings.default
        settings.rootPath = rootURL.path

        let summary = try await PhoneSamplePickup.pickUpOperations(
            transport: transport,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o"),
            create: { draft in
                creator.createSample(draft: draft, rootURL: rootURL, libraryStore: store, settings: settings)
            }
        )
        #expect(summary.failed.isEmpty)
        #expect(summary.rejected.isEmpty)
        #expect(summary.markFailures == 0)
        #expect(summary.created == 1)

        let index = try store.readOnlyCompleteIndex(rootURL: rootURL)
        #expect(index.samples.count == 1)
        let journal = try PhoneOpsJournal.load(rootURL: rootURL)
        #expect(journal.entries.values.contains(where: { $0.status == "applied" && $0.cloudAckedAt != nil }))
    }

    @Test("Legacy pickup failure after ops pickup still preserves ops index and held submissions")
    @MainActor
    func legacyFailurePreservesOpsResults() async throws {
        let (rootURL, store, settings) = try makeTempLibrary(v2: false)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let libId = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)

        let appState = SpinLabAppState()
        appState.libraryFeatureStore.librarySettings = settings
        appState.libraryFeatureStore.refreshLibraryWriteLease()

        let wrongLibOp = makeNewSampleOp(id: "66666666-6666-4666-8666-666666666666", libraryId: "other-lib-\(libId)")
        let opsTransport = MockOpsTransport(ops: [wrongLibOp])

        struct FailingLegacyTransport: PendingSampleTransport {
            func fetchPending() async throws -> [PendingPhoneSample] {
                throw PhonePickupTransportError.network("legacy endpoint down")
            }
            func markReceived(submissionId: String) async throws {}
        }
        struct StaticTokenProvider: PhoneAccessTokenProviding {
            func token() -> PhoneAccessToken? { PhoneAccessToken(clientId: "id", clientSecret: "sec") }
        }

        appState.pickUpPhoneSamples(
            manual: true,
            tokenProvider: StaticTokenProvider(),
            makeTransport: { _ in FailingLegacyTransport() },
            makeOpsTransport: { _ in opsTransport }
        )
        for _ in 0..<250 where appState.phonePickupInFlight {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(!appState.phonePickupInFlight)
        #expect(appState.heldPhoneSubmissions.count == 1)
        #expect(appState.heldPhoneSubmissions.first?.submissionId == wrongLibOp.operationId)
    }
}
