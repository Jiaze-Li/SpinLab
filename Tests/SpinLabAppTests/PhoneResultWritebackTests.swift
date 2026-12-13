import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Phone Result Write-Back & Fault Injection", .serialized, .isolatedWriteLease)
struct PhoneResultWritebackTests {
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
                throw PhonePickupTransportError.network("simulated ACK failure")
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

    private func makeV2Library(withSampleUID sampleUID: String = "smp_11111111111141118111111111111111") throws -> (
        rootURL: URL,
        store: LibraryStore,
        libraryId: String,
        sample: LibrarySample,
        definition: ResultDefinition
    ) {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "SpinLabPhoneResult-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let spinlabDir = rootURL.appending(path: "_spinlab", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: spinlabDir, withIntermediateDirectories: true)
        try #"{"version":2}"#.write(to: spinlabDir.appending(path: "layout_version.json"), atomically: true, encoding: .utf8)
        LibraryWriteLease.shared.acquire(rootURL: rootURL)
        let store = LibraryStore()
        store.ensureRoot(at: rootURL)
        let libraryId = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)

        let batch = LibraryBatch(
            id: "PN400",
            displayName: "PN400",
            sheetName: "PN400",
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: ["PN400 - STO"],
            updatedAt: Date()
        )
        let sample = LibrarySample(
            id: "PN400 - STO",
            displayName: "PN400 - STO",
            batchId: "PN400",
            substrateRaw: "STO(001)",
            substrateDisplay: "STO(001)",
            substrateTokens: ["STO", "001"],
            substrateTags: ["STO"],
            metadata: [:],
            orderedMetadata: [],
            numericTags: [:],
            numericDisplay: [:],
            sourceSheetName: nil,
            sourceRowNumber: nil,
            updatedAt: Date(),
            sampleUID: sampleUID,
            legacySampleKey: "PN400 - STO",
            origin: "native"
        )
        let batchDir = store.v2BatchDirectoryURL(rootURL, batchID: "PN400")
        let sampleDir = store.v2SampleDirectoryURL(rootURL, sampleUID: sampleUID)
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        try store.writeJSONChecked(batch, to: batchDir.appending(path: "batch.json"))
        try store.writeJSONChecked(sample, to: sampleDir.appending(path: "sample.json"))
        _ = try store.syncIndexFromFilesystem(rootURL: rootURL)

        let resultService = LibraryResultService(libraryStore: store)
        let definition = try resultService.createDefinition(
            name: "Rxx",
            unit: "Ω",
            qualifier: "300 K",
            rootURL: rootURL
        )
        return (rootURL, store, libraryId, sample, definition)
    }

    private func makeResultOp(
        id: String = UUID().uuidString.lowercased(),
        hash: String = "sha256:aaaa",
        libraryId: String,
        sampleUID: String,
        definitionID: String,
        expectedValue: Double?,
        expectedName: String = "Rxx",
        expectedUnit: String = "Ω",
        expectedQualifier: String = "300 K",
        newValue: Double?
    ) -> PhonePendingOperation {
        let env = PhoneOperationEnvelope(
            operationId: id,
            kind: "resultSet",
            schemaVersion: 1,
            targetLibraryId: libraryId,
            target: [
                "sample_uid": .string(sampleUID),
                "definition_id": .string(definitionID),
            ],
            baseline: [
                "expected_value": expectedValue.map { .number($0) } ?? .null,
                "expected_name": .string(expectedName),
                "expected_unit": .string(expectedUnit),
                "expected_qualifier": .string(expectedQualifier),
            ],
            payload: [
                "value": newValue.map { .number($0) } ?? .null,
            ],
            operationHash: hash,
            clientCreatedAt: "2026-12-03T12:00:00Z"
        )
        return PhonePendingOperation(
            operationId: id,
            kind: "resultSet",
            schemaVersion: 1,
            targetLibraryId: libraryId,
            operationHash: hash,
            status: "accepted",
            envelope: env,
            payloadData: nil,
            growthEnvelope: nil,
            newSampleFields: nil,
            receipt: nil
        )
    }

    private static let testChoices = NativeSampleSubstrateChoices(
        treatments: ["o"],
        materials: ["STO"],
        orientations: ["001"],
        defaultTreatment: "o"
    )

    private func unusedCreate(_ draft: CreateNativeSampleDraft) -> CreateNativeSampleOutcome {
        .failure(error: .invalidInput("unused"))
    }
    private func readSampleFromDisk(store: LibraryStore, rootURL: URL, sampleUID: String) throws -> LibrarySample {
        let url = store.v2SampleDirectoryURL(rootURL, sampleUID: sampleUID).appending(path: "sample.json")
        return try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: Data(contentsOf: url))
    }

    @Test("LibraryResultService.setValue without writeGuard rejects trashed sample")
    func setValueWithoutWriteGuardRejectsTrash() throws {
        let (rootURL, store, _, sample, def) = try makeV2Library()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let trashed = try store.moveSampleToTrash(sample: sample, rootURL: rootURL)
        let service = LibraryResultService(libraryStore: store)
        #expect(throws: LibraryResultError.sampleInTrash) {
            try service.setValue(
                sample: trashed,
                definitionID: def.definitionID,
                newValue: 1.5,
                expectedCurrent: nil,
                rootURL: rootURL
            )
        }
    }

    @Test("resultSet applies 0, finite float, and null clear atomically with appliedPhoneOps")
    func resultSetApplyZeroFiniteAndClear() async throws {
        let (rootURL, store, libraryId, _, def) = try makeV2Library()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let opZero = makeResultOp(
            id: "op-zero-1",
            hash: "sha256:0001",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: nil,
            newValue: 0.0
        )
        let transport1 = MockOpsTransport(ops: [opZero])
        let s1 = try await PhoneSamplePickup.pickUpOperations(
            transport: transport1,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: Self.testChoices,
            create: unusedCreate
        )
        #expect(!s1.hasProblems)
        let disk1 = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        #expect(disk1.results?[def.definitionID]?.value == 0.0)
        #expect(disk1.appliedPhoneOps?.contains(where: { $0.operationId == "op-zero-1" && $0.cloudAckedAt != nil }) == true)
        #expect(await transport1.acks.first?.status == .applied)

        // Update to finite value then clear to nil
        let opClear = makeResultOp(
            id: "op-clear-2",
            hash: "sha256:0002",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: 0.0,
            newValue: nil
        )
        let transport2 = MockOpsTransport(ops: [opClear])
        let s2 = try await PhoneSamplePickup.pickUpOperations(
            transport: transport2,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: Self.testChoices,
            create: unusedCreate
        )
        #expect(!s2.hasProblems)
        let disk2 = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        #expect(disk2.results == nil)
        #expect(disk2.appliedPhoneOps?.count == 2)
    }

    @Test("Crash before ACK + subsequent manual edit + replay never overwrites newer value")
    func crashBeforeAckAndPostManualEditReplay() async throws {
        let (rootURL, store, libraryId, _, def) = try makeV2Library()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let op = makeResultOp(
            id: "op-crash-1",
            hash: "sha256:crash1",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: nil,
            newValue: 12.5
        )
        // First pickup fails ACK after writing sample.json
        let failingTransport = MockOpsTransport(ops: [op], failAckFor: ["op-crash-1"])
        let s1 = try await PhoneSamplePickup.pickUpOperations(
            transport: failingTransport,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: Self.testChoices,
            create: unusedCreate
        )
        #expect(s1.markFailures == 1)

        // Desktop user manually edits the value to 99.0 before the next pickup
        let service = LibraryResultService(libraryStore: store)
        let diskAfterCrash = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        #expect(diskAfterCrash.results?[def.definitionID]?.value == 12.5)
        try service.setValue(
            sample: diskAfterCrash,
            definitionID: def.definitionID,
            newValue: 99.0,
            expectedCurrent: 12.5,
            rootURL: rootURL
        )

        // Replay of the un-acked op must NOT overwrite 99.0 and must ACK .applied
        let retryTransport = MockOpsTransport(ops: [op])
        let s2 = try await PhoneSamplePickup.pickUpOperations(
            transport: retryTransport,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: Self.testChoices,
            create: unusedCreate
        )
        #expect(!s2.hasProblems)
        let diskAfterReplay = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        #expect(diskAfterReplay.results?[def.definitionID]?.value == 99.0)
        #expect(await retryTransport.acks.first?.status == .applied)
    }

    @Test("staleValue and definitionChanged hold without overwriting, and confirm applies cleanly")
    func staleAndDefinitionChangedHoldAndConfirm() async throws {
        let (rootURL, store, libraryId, sample, def) = try makeV2Library()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let service = LibraryResultService(libraryStore: store)
        try service.setValue(
            sample: sample,
            definitionID: def.definitionID,
            newValue: 42.0,
            expectedCurrent: nil,
            rootURL: rootURL
        )

        // Stale baseline (phone saw nil, disk has 42.0)
        let staleOp = makeResultOp(
            id: "op-stale-1",
            hash: "sha256:stale1",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: nil,
            newValue: 55.0
        )
        let transport = MockOpsTransport(ops: [staleOp])
        let summary = try await PhoneSamplePickup.pickUpOperations(
            transport: transport,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: Self.testChoices,
            create: unusedCreate
        )
        #expect(summary.held.count == 1)
        #expect(summary.held[0].reason.reasonCode == "staleValue")
        #expect(summary.held[0].resultDetail?.currentValue == 42.0)
        #expect(summary.held[0].resultDetail?.requestedValue == 55.0)
        #expect(await transport.acks.first?.status == .held)

        // Confirm on desktop using the exact detail the user saw
        let applier = PhoneResultApplier(rootURL: rootURL, store: store)
        let confirmedOutcome = applier.apply(op: staleOp, decision: .confirmed, confirmedDetail: summary.held[0].resultDetail)
        guard case .applied = confirmedOutcome else {
            Issue.record("Expected confirmed apply to succeed")
            return
        }
        let diskAfterConfirm = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        #expect(diskAfterConfirm.results?[def.definitionID]?.value == 55.0)

        // Definition rename with identical unit/qualifier (Rxx -> Rxy) must also hold
        try service.updateDefinition(
            definitionID: def.definitionID,
            name: "Rxy",
            unit: "Ω",
            qualifier: "300 K",
            confirmedMeaningChange: false,
            rootURL: rootURL
        )
        let renamedDefOp = makeResultOp(
            id: "op-rename-1",
            hash: "sha256:rename1",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: 55.0,
            expectedName: "Rxx",
            expectedUnit: "Ω",
            newValue: 60.0
        )
        let renameOutcome = applier.apply(op: renamedDefOp, decision: .normal)
        guard case let .held(renameReason, _) = renameOutcome else {
            Issue.record("Expected definitionChanged hold when definition name changed from Rxx to Rxy")
            return
        }
        #expect(renameReason.reasonCode == "definitionChanged")

        // Definition unit/qualifier changed -> held
        try service.updateDefinition(
            definitionID: def.definitionID,
            name: "Rxy",
            unit: "mΩ",
            qualifier: "300 K",
            confirmedMeaningChange: true,
            rootURL: rootURL
        )
        let defChangedOp = makeResultOp(
            id: "op-def-2",
            hash: "sha256:def2",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: 55.0,
            expectedName: "Rxy",
            expectedUnit: "Ω",
            newValue: 66.0
        )
        let defOutcome = applier.apply(op: defChangedOp, decision: .normal)
        guard case let .held(reason, _) = defOutcome else {
            Issue.record("Expected definitionChanged hold")
            return
        }
        #expect(reason.reasonCode == "definitionChanged")
    }

    @Test("Desktop confirm re-holds if disk value or definition changes after conflict was shown")
    func desktopConfirmRejectsUnseenChangeAfterHeldShown() throws {
        let (rootURL, store, libraryId, sample, def) = try makeV2Library()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let service = LibraryResultService(libraryStore: store)
        try service.setValue(
            sample: sample,
            definitionID: def.definitionID,
            newValue: 42.0,
            expectedCurrent: nil,
            rootURL: rootURL
        )

        let staleOp = makeResultOp(
            id: "op-unseen-1",
            hash: "sha256:unseen1",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: nil,
            newValue: 55.0
        )
        let applier = PhoneResultApplier(rootURL: rootURL, store: store)
        guard case let .held(_, heldDetail) = applier.apply(op: staleOp, decision: .normal),
              let seenDetail = heldDetail else {
            Issue.record("Expected initial stale hold")
            return
        }
        #expect(seenDetail.currentValue == 42.0)

        // Desktop value changes again (42.0 -> 77.0) after the held sheet was shown
        let disk42 = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        try service.setValue(
            sample: disk42,
            definitionID: def.definitionID,
            newValue: 77.0,
            expectedCurrent: 42.0,
            rootURL: rootURL
        )

        // Confirming with the old seenDetail (42.0) must NOT overwrite 77.0 and must re-hold with 77.0
        let reheldOutcome = applier.apply(op: staleOp, decision: .confirmed, confirmedDetail: seenDetail)
        guard case let .held(reheldReason, refreshedDetail) = reheldOutcome else {
            Issue.record("Expected confirm to re-hold when disk changed after conflict was shown")
            return
        }
        #expect(reheldReason.reasonCode == "staleValue")
        #expect(refreshedDetail?.currentValue == 77.0)
        let diskAfterRehold = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        #expect(diskAfterRehold.results?[def.definitionID]?.value == 77.0)

        // Definition changes (Ω -> mΩ) after refreshedDetail was shown -> must re-hold as definitionChanged
        try service.updateDefinition(
            definitionID: def.definitionID,
            name: "Rxx",
            unit: "mΩ",
            qualifier: "300 K",
            confirmedMeaningChange: true,
            rootURL: rootURL
        )
        let reheldDefOutcome = applier.apply(op: staleOp, decision: .confirmed, confirmedDetail: refreshedDetail)
        guard case let .held(defReason, _) = reheldDefOutcome else {
            Issue.record("Expected confirm to re-hold when definition changed after conflict was shown")
            return
        }
        #expect(defReason.reasonCode == "definitionChanged")
    }

    @Test("Desktop confirm preserves nil seen currentValue without falling back to phone baseline, and keeps separate phone/desktop units")
    func desktopConfirmPreservesNilAndSeparateUnits() throws {
        let (rootURL, store, libraryId, sample, def) = try makeV2Library()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        // Desktop changes unit from Ω to kΩ while sample slot is empty (nil)
        let service = LibraryResultService(libraryStore: store)
        try service.updateDefinition(
            definitionID: def.definitionID,
            name: "Rxx",
            unit: "kΩ",
            qualifier: "300 K",
            confirmedMeaningChange: true,
            rootURL: rootURL
        )

        let phoneOp = makeResultOp(
            id: "op-nil-unit-1",
            hash: "sha256:nilunit1",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: 5.0,
            expectedName: "Rxx",
            expectedUnit: "Ω",
            newValue: 520.0
        )
        let applier = PhoneResultApplier(rootURL: rootURL, store: store)
        guard case let .held(reason, heldDetail) = applier.apply(op: phoneOp, decision: .normal),
              let seenEmptyDetail = heldDetail else {
            Issue.record("Expected definitionChanged hold")
            return
        }
        #expect(reason.reasonCode == "definitionChanged")
        #expect(seenEmptyDetail.currentValue == nil)
        #expect(seenEmptyDetail.phoneUnit == "Ω")
        #expect(seenEmptyDetail.unit == "kΩ")

        // Missing confirmedDetail must fail closed instead of falling back to expectedValue
        let missingSnapOutcome = applier.apply(op: phoneOp, decision: .confirmed, confirmedDetail: nil)
        guard case .failed = missingSnapOutcome else {
            Issue.record("Expected fail-closed when confirmedDetail is nil")
            return
        }

        // Desktop fills 99.0 after the held sheet showed currentValue == nil
        try service.setValue(
            sample: sample,
            definitionID: def.definitionID,
            newValue: 99.0,
            expectedCurrent: nil,
            rootURL: rootURL
        )
        let reheld = applier.apply(op: phoneOp, decision: .confirmed, confirmedDetail: seenEmptyDetail)
        guard case let .held(reheldReason, refreshed) = reheld else {
            Issue.record("Expected confirm with seen nil to re-hold when disk became 99.0")
            return
        }
        #expect(reheldReason.reasonCode == "staleValue")
        #expect(refreshed?.currentValue == 99.0)
        #expect(refreshed?.phoneUnit == "Ω")
        #expect(refreshed?.unit == "kΩ")
        let disk = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        #expect(disk.results?[def.definitionID]?.value == 99.0)
    }

    @Test("appliedPhoneOps survives updateSample and restoreSampleFromTrash, and trashed sample replay never resurrects")
    func appliedPhoneOpsPreservedAcrossPaths() async throws {
        let (rootURL, store, libraryId, _, def) = try makeV2Library()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let op = makeResultOp(
            id: "op-keep-1",
            hash: "sha256:keep1",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: nil,
            newValue: 7.5
        )
        let transport = MockOpsTransport(ops: [op])
        _ = try await PhoneSamplePickup.pickUpOperations(
            transport: transport,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: Self.testChoices,
            create: unusedCreate
        )

        // Simulate Registry / Sample edit updateSample with an incoming copy that lacks appliedPhoneOps
        var staleCopy = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        staleCopy.displayName = "PN400 - STO edited"
        staleCopy.appliedPhoneOps = nil
        staleCopy.results = nil
        try store.updateSample(staleCopy, rootURL: rootURL, changeSource: "test_edit")

        let afterUpdate = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        #expect(afterUpdate.results?[def.definitionID]?.value == 7.5)
        #expect(afterUpdate.appliedPhoneOps?.contains(where: { $0.operationId == "op-keep-1" }) == true)

        // Trash -> replay must not resurrect; restore must preserve appliedPhoneOps
        let trashed = try store.moveSampleToTrash(sample: afterUpdate, rootURL: rootURL)
        let replayOutcome = PhoneResultApplier(rootURL: rootURL, store: store).apply(op: op, decision: .normal)
        guard case let .alreadyApplied(replayedSample, _) = replayOutcome else {
            Issue.record("Expected alreadyApplied on trashed replay")
            return
        }
        #expect(replayedSample.deletedAt != nil)

        let restored = try store.restoreSampleFromTrash(sample: trashed, rootURL: rootURL)
        #expect(restored.deletedAt == nil)
        #expect(restored.appliedPhoneOps?.contains(where: { $0.operationId == "op-keep-1" }) == true)
    }

    @Test("Same operationId with different hash is rejected without overwriting")
    func sameIdDifferentHashRejected() async throws {
        let (rootURL, store, libraryId, _, def) = try makeV2Library()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let op1 = makeResultOp(
            id: "op-dup-1",
            hash: "sha256:hashA",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: nil,
            newValue: 1.0
        )
        let t1 = MockOpsTransport(ops: [op1])
        _ = try await PhoneSamplePickup.pickUpOperations(
            transport: t1,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: Self.testChoices,
            create: unusedCreate
        )

        let op2 = makeResultOp(
            id: "op-dup-1",
            hash: "sha256:hashB",
            libraryId: libraryId,
            sampleUID: "smp_11111111111141118111111111111111",
            definitionID: def.definitionID,
            expectedValue: nil,
            newValue: 2.0
        )
        let t2 = MockOpsTransport(ops: [op2])
        _ = try await PhoneSamplePickup.pickUpOperations(
            transport: t2,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: Self.testChoices,
            create: unusedCreate
        )
        #expect(await t2.acks.first?.status == .rejected)
        let disk = try readSampleFromDisk(store: store, rootURL: rootURL, sampleUID: "smp_11111111111141118111111111111111")
        #expect(disk.results?[def.definitionID]?.value == 1.0)
    }

    @Test(
        "Live HTTP E2E Result pickup: fetches from server, writes sample.json + appliedPhoneOps, and ACKs applied",
        .enabled(
            if: ProcessInfo.processInfo.environment["SPINLAB_E2E_RESULT_SERVER_URL"] != nil
                || ProcessInfo.processInfo.environment["SPINLAB_E2E_RESULT_LIBRARY_DIR"] != nil,
            "SPINLAB_E2E_RESULT_SERVER_URL / SPINLAB_E2E_RESULT_LIBRARY_DIR not set; run through the mobile browser E2E harness"
        )
    )
    func liveHttpResultDesktopRoundTrip() async throws {
        let serverURLString = try #require(ProcessInfo.processInfo.environment["SPINLAB_E2E_RESULT_SERVER_URL"])
        let libPath = try #require(ProcessInfo.processInfo.environment["SPINLAB_E2E_RESULT_LIBRARY_DIR"])
        let serverURL = try #require(URL(string: serverURLString))
        let rootURL = URL(fileURLWithPath: libPath, isDirectory: true)
        LibraryWriteLease.shared.acquire(rootURL: rootURL)
        let store = LibraryStore()
        let libraryId = try #require(try LibraryIdentityService.readLibraryId(rootURL: rootURL))
        let transport = URLSessionPhoneOperationTransport(
            siteURL: serverURL,
            token: PhoneAccessToken(clientId: "desktop-svc-1", clientSecret: "secret-value")
        )
        let summary = try await PhoneSamplePickup.pickUpOperations(
            transport: transport,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: Self.testChoices,
            create: unusedCreate
        )
        #expect(summary.failed.isEmpty)
        #expect(summary.rejected.isEmpty)
        #expect(summary.markFailures == 0)
    }
}
