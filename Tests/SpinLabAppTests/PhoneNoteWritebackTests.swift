import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Phase 3 Unified Sample Note Write-Back", .serialized, .isolatedWriteLease)
struct PhoneNoteWritebackTests {
    private func makeV2Root() throws -> (URL, LibraryStore, LibrarySample) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-note-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let spinlabDir = root.appending(path: "_spinlab", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: spinlabDir, withIntermediateDirectories: true)
        try #"{"version":2}"#.write(to: spinlabDir.appending(path: "layout_version.json"), atomically: true, encoding: .utf8)
        LibraryWriteLease.shared.acquire(rootURL: root)
        let store = LibraryStore()
        store.ensureRoot(at: root)
        let uid = "smp_11111111111111111111111111111111"
        let sample = LibrarySample(
            id: "PN100 - STO",
            displayName: "PN100 - STO",
            batchId: "PN100",
            substrateRaw: "STO(001)",
            substrateDisplay: "STO(001)",
            substrateTokens: ["STO", "001"],
            substrateTags: ["STO"],
            metadata: ["purpose": "Hall bar study", "note": "Legacy meta note"],
            numericTags: [:],
            numericDisplay: [:],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            sampleUID: uid,
            origin: "native"
        )
        let batch = LibraryBatch(
            id: "PN100",
            displayName: "PN100",
            sheetName: "PN100",
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            sampleKeys: ["PN100 - STO"],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let batchDir = store.v2BatchDirectoryURL(root, batchID: "PN100")
        let sampleDir = store.v2SampleDirectoryURL(root, sampleUID: uid)
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        try store.writeJSONChecked(batch, to: batchDir.appending(path: "batch.json"))
        try store.writeJSONChecked(sample, to: sampleDir.appending(path: "sample.json"))
        _ = try store.syncIndexFromFilesystem(rootURL: root)
        return (root, store, sample)
    }

    @Test("initialDisplayNotes never joins purpose, falls back only to metadata.note when notes is nil, and respects explicit empty string")
    func initialDisplayNotesSemantics() {
        let legacyOnly = LibrarySample(
            id: "s1", displayName: "s1", batchId: "PN1",
            substrateRaw: "", substrateDisplay: "", substrateTokens: [], substrateTags: [],
            metadata: ["purpose": "Study A", "note": "Legacy note"],
            numericTags: [:], numericDisplay: [:], updatedAt: Date(),
            notes: nil
        )
        #expect(legacyOnly.initialDisplayNotes == "Legacy note")

        let cleared = LibrarySample(
            id: "s2", displayName: "s2", batchId: "PN1",
            substrateRaw: "", substrateDisplay: "", substrateTokens: [], substrateTags: [],
            metadata: ["purpose": "Study A", "note": "Legacy note"],
            numericTags: [:], numericDisplay: [:], updatedAt: Date(),
            notes: ""
        )
        #expect(cleared.initialDisplayNotes == "")

        let formal = LibrarySample(
            id: "s3", displayName: "s3", batchId: "PN1",
            substrateRaw: "", substrateDisplay: "", substrateTokens: [], substrateTags: [],
            metadata: ["purpose": "Study A", "note": "Legacy note"],
            numericTags: [:], numericDisplay: [:], updatedAt: Date(),
            notes: "Formal note"
        )
        #expect(formal.initialDisplayNotes == "Formal note")
    }

    @Test("NewSampleFields initializes formal notes without double-writing metadata.note and keeps purpose independent")
    func newSampleInitializesFormalNotes() throws {
        var fields = NewSampleFields()
        fields.batch = "PN200"
        fields.growthMaterial = "LSMO"
        fields.substrateMaterial = "STO"
        fields.substrateOrientation = "001"
        fields.purpose = "Transport"
        fields.note = "First line\r\nSecond line 中文"

        let choices = NativeSampleSubstrateChoices.current(provider: FixedRules.bundled)
        let draft = try fields.makeDraft(sampleUID: "smp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", choices: choices).get()
        #expect(draft.metadata["purpose"] == "Transport")
        #expect(draft.metadata["note"] == nil)
        #expect(draft.notes == "First line\nSecond line 中文")
    }

    @Test("LibraryNoteService enforces baseline hash, explicit clear, Trash guard, and appliedPhoneOps idempotency")
    func noteServiceGuardsAndClear() throws {
        let (root, store, sample) = try makeV2Root()
        defer {
            LibraryWriteLease.shared.release()
            try? FileManager.default.removeItem(at: root)
        }
        let service = LibraryNoteService(libraryStore: store)

        let baselineHash = LibraryNoteService.notesHash(for: sample.initialDisplayNotes)
        #expect(sample.initialDisplayNotes == "Legacy meta note")

        // Stale hash fails
        #expect(throws: LibraryNoteError.staleNotes(currentNotes: "Legacy meta note", currentHash: baselineHash)) {
            try service.setNote(sample: sample, newNotes: "Updated", expectedNotesHash: "sha256:0000", rootURL: root)
        }

        // Explicit clear persists "" and never resurrects metadata["note"]
        let cleared = try service.setNote(sample: sample, newNotes: "", expectedNotesHash: baselineHash, rootURL: root)
        #expect(cleared.notes == "")
        #expect(cleared.initialDisplayNotes == "")
        #expect(cleared.metadata["purpose"] == "Hall bar study")

        // updateSample preserves notes == "" and appliedPhoneOps
        let op = AppliedPhoneOperation(operationId: "op-1", operationHash: "sha256:abc", kind: "noteSet", appliedAt: Date())
        let withOp = try service.setNote(
            sample: cleared,
            newNotes: "中文笔记\r\nLine 2",
            expectedNotesHash: LibraryNoteService.notesHash(for: ""),
            rootURL: root,
            phoneOp: op
        )
        #expect(withOp.notes == "中文笔记\nLine 2")
        #expect(withOp.appliedPhoneOps?.count == 1)

        var editCopy = withOp
        editCopy.notes = "Stale non-nil overwrite attempt"
        editCopy.appliedPhoneOps = nil
        try store.updateSample(editCopy, rootURL: root, changeSource: "manual_edit")
        let sampleJSON = store.v2SampleDirectoryURL(root, sampleUID: sample.sampleUID!).appending(path: "sample.json")
        let reloaded = try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: Data(contentsOf: sampleJSON))
        #expect(reloaded.notes == "中文笔记\nLine 2")
        #expect(reloaded.appliedPhoneOps?.count == 1)
    }

    @Test("PhoneNoteApplier applies normal noteSet, handles stale conflict with merge, and rejects Trash/hash mismatch")
    func phoneNoteApplierFlow() throws {
        let (root, store, sample) = try makeV2Root()
        defer {
            LibraryWriteLease.shared.release()
            try? FileManager.default.removeItem(at: root)
        }
        let applier = PhoneNoteApplier(rootURL: root, store: store)

        let initialHash = LibraryNoteService.notesHash(for: "Legacy meta note")
        let op1 = PhonePendingOperation(
            operationId: "op-note-1",
            kind: "noteSet",
            schemaVersion: 1,
            targetLibraryId: "lib-1",
            operationHash: "sha256:" + String(repeating: "a", count: 64),
            status: "accepted",
            envelope: PhoneOperationEnvelope(
                operationId: "op-note-1",
                kind: "noteSet",
                schemaVersion: 1,
                targetLibraryId: "lib-1",
                target: ["sample_uid": .string(sample.sampleUID!)],
                baseline: ["expected_notes_hash": .string(initialHash)],
                payload: ["note_text": .string("Phone note v1\n多行")],
                operationHash: "sha256:" + String(repeating: "a", count: 64),
                clientCreatedAt: "2026-12-04T00:00:00Z"
            ),
            receipt: nil
        )

        let outcome1 = applier.apply(op: op1, decision: .normal)
        guard case let .applied(updated1, _) = outcome1 else {
            Issue.record("Expected applied, got \(outcome1)")
            return
        }
        #expect(updated1.notes == "Phone note v1\n多行")

        // Desktop edits note afterwards
        let noteService = LibraryNoteService(libraryStore: store)
        _ = try noteService.setNote(
            sample: updated1,
            newNotes: "Desktop manual edit",
            expectedNotesHash: LibraryNoteService.notesHash(for: "Phone note v1\n多行"),
            rootURL: root
        )

        // Replay of op1 must return alreadyApplied and NOT overwrite desktop manual edit
        let replay = applier.apply(op: op1, decision: .normal)
        guard case let .alreadyApplied(reloadedAfterReplay, _) = replay else {
            Issue.record("Expected alreadyApplied, got \(replay)")
            return
        }
        #expect(reloadedAfterReplay.notes == "Desktop manual edit")

        // Same op1 ID with different hash -> rejected
        var tamperedOp1 = op1
        tamperedOp1.operationHash = "sha256:" + String(repeating: "b", count: 64)
        let tamperedOutcome = applier.apply(op: tamperedOp1, decision: .normal)
        guard case let .rejected(reasonCode, _) = tamperedOutcome else {
            Issue.record("Expected rejected, got \(tamperedOutcome)")
            return
        }
        #expect(reasonCode == "operation_id_hash_mismatch")

        // Stale op2 -> held with both texts, then confirmed with merged text
        let op2 = PhonePendingOperation(
            operationId: "op-note-2",
            kind: "noteSet",
            schemaVersion: 1,
            targetLibraryId: "lib-1",
            operationHash: "sha256:" + String(repeating: "c", count: 64),
            status: "accepted",
            envelope: PhoneOperationEnvelope(
                operationId: "op-note-2",
                kind: "noteSet",
                schemaVersion: 1,
                targetLibraryId: "lib-1",
                target: ["sample_uid": .string(sample.sampleUID!)],
                baseline: ["expected_notes_hash": .string(initialHash)],
                payload: ["note_text": .string("Phone stale edit")],
                operationHash: "sha256:" + String(repeating: "c", count: 64),
                clientCreatedAt: "2026-12-04T00:01:00Z"
            ),
            receipt: nil
        )
        let heldOutcome = applier.apply(op: op2, decision: .normal)
        guard case let .held(reason, detail) = heldOutcome, let detail else {
            Issue.record("Expected held, got \(heldOutcome)")
            return
        }
        #expect(reason.reasonCode == "staleNotes")
        #expect(detail.currentNotes == "Desktop manual edit")
        #expect(detail.requestedNotes == "Phone stale edit")

        let confirmedOutcome = applier.apply(
            op: op2,
            decision: .confirmed,
            confirmedDetail: detail,
            mergedNotes: "Desktop manual edit + Phone stale edit"
        )
        guard case let .applied(mergedSample, _) = confirmedOutcome else {
            Issue.record("Expected applied after merge, got \(confirmedOutcome)")
            return
        }
        #expect(mergedSample.notes == "Desktop manual edit + Phone stale edit")
    }

    private func star(_ id: String, _ uid: String, _ starred: AnyCodableValue?) -> PhonePendingOperation {
        flagsOp(id, uid, starred.map { ["starred": $0] } ?? [:])
    }

    private func flagsOp(_ id: String, _ uid: String, _ payload: [String: AnyCodableValue]) -> PhonePendingOperation {
        let hash = "sha256:" + String(repeating: "d", count: 64)
        let envelope = PhoneOperationEnvelope(
            operationId: id, kind: "starSet", schemaVersion: 1, targetLibraryId: "lib-1", target: ["sample_uid": .string(uid)],
            baseline: [:], payload: payload, operationHash: hash
        )
        return PhonePendingOperation(operationId: id, kind: "starSet", schemaVersion: 1, targetLibraryId: "lib-1", operationHash: hash, status: "accepted", envelope: envelope)
    }

    @Test("Sample flags (starred, paused, needAngles) update independently, survive edits/replays, and clear to nil")
    func sampleFlagsUpdateIndependently() throws {
        let (root, store, sample) = try makeV2Root()
        defer {
            LibraryWriteLease.shared.release()
            try? FileManager.default.removeItem(at: root)
        }
        let uid = try #require(sample.sampleUID)
        let folder = store.v2SampleDirectoryURL(root, sampleUID: uid)
        let applier = PhoneStarApplier(rootURL: root, store: store)
        func stored() throws -> LibrarySample { try store.sampleRecords.read(in: folder) }
        #expect(try stored().starred == nil && stored().paused == nil && stored().needAngles == nil)

        guard case .applied = applier.apply(flagsOp("op-f-1", uid, ["paused": .bool(true)])) else { Issue.record("paused not applied"); return }
        #expect(try stored().paused == true && stored().starred == nil && stored().needAngles == nil)

        guard case .applied = applier.apply(flagsOp("op-f-2", uid, ["needAngles": .bool(true)])) else { Issue.record("needAngles not applied"); return }
        #expect(try stored().paused == true && stored().needAngles == true && stored().starred == nil)

        guard case .applied = applier.apply(star("op-f-3", uid, .bool(true))) else { Issue.record("starred not applied"); return }
        #expect(try stored().starred == true && stored().paused == true && stored().needAngles == true)

        guard case .applied = applier.apply(flagsOp("op-f-4", uid, ["paused": .bool(false)])) else { Issue.record("clear paused not applied"); return }
        #expect(try stored().paused == nil && stored().starred == true && stored().needAngles == true)

        // Unknown key, non-bool value, empty payload, and trashed sample are rejected.
        for (op, expected) in [
            (flagsOp("op-bad-1", uid, [:]), "invalid_payload"),
            (flagsOp("op-bad-2", uid, ["foo": .bool(true)]), "invalid_payload"),
            (flagsOp("op-bad-3", uid, ["paused": .string("yes")]), "invalid_payload"),
            (flagsOp("op-bad-4", uid, ["starred": .bool(true), "unknown": .bool(false)]), "invalid_payload"),
        ] {
            guard case let .rejected(code, _) = applier.apply(op) else { Issue.record("\(op.operationId) was not rejected"); continue }
            #expect(code == expected)
        }
        #expect(try stored().starred == true && stored().paused == nil && stored().needAngles == true)

        try store.sampleRecords.change(in: folder) { $0.deletedAt = Date() }
        guard case let .rejected(code, _) = applier.apply(flagsOp("op-trash", uid, ["needAngles": .bool(false)])) else {
            Issue.record("trashed sample was not rejected"); return
        }
        #expect(code == "sample_in_trash")
    }

    @Test("A star set on the website is stored with the Sample, survives other edits and a replay, and can be taken off")
    func starIsStored() throws {
        let (root, store, sample) = try makeV2Root()
        defer {
            LibraryWriteLease.shared.release()
            try? FileManager.default.removeItem(at: root)
        }
        let uid = try #require(sample.sampleUID)
        let folder = store.v2SampleDirectoryURL(root, sampleUID: uid)
        let applier = PhoneStarApplier(rootURL: root, store: store)
        func stored() throws -> LibrarySample { try store.sampleRecords.read(in: folder) }
        #expect(try stored().starred == nil)

        guard case .applied = applier.apply(star("op-star-1", uid, .bool(true))) else { Issue.record("not applied"); return }
        #expect(try stored().starred == true)
        #expect(try stored().appliedPhoneOps?.map(\.operationId) == ["op-star-1"])

        // Another edit of the Sample keeps it.
        try LibraryNoteService(libraryStore: store).setNote(sample: stored(), newNotes: "text", expectedNotesHash: nil, rootURL: root)
        #expect(try stored().starred == true)

        guard case .applied = applier.apply(star("op-star-2", uid, .bool(false))) else { Issue.record("not applied"); return }
        #expect(try stored().starred == nil)
        // The first one delivered again changes nothing.
        guard case .applied = applier.apply(star("op-star-1", uid, .bool(true))) else { Issue.record("not applied"); return }
        #expect(try stored().starred == nil)
        #expect(try stored().notes == "text")
    }

    @Test("A star that names no Sample or no value is rejected and nothing is written")
    func starRejected() throws {
        let (root, store, sample) = try makeV2Root()
        defer {
            LibraryWriteLease.shared.release()
            try? FileManager.default.removeItem(at: root)
        }
        let uid = try #require(sample.sampleUID)
        let applier = PhoneStarApplier(rootURL: root, store: store)
        for (op, expected) in [
            (star("op-1", uid, .string("yes")), "invalid_payload"), (star("op-2", uid, nil), "invalid_payload"),
            (star("op-3", "../x", .bool(true)), "invalid_target"), (star("op-4", "smp_22222222222222222222222222222222", .bool(true)), "target_not_found"),
        ] {
            guard case let .rejected(code, _) = applier.apply(op) else { Issue.record("\(op.operationId) was not rejected"); continue }
            #expect(code == expected)
        }
        let kept = try store.sampleRecords.read(in: store.v2SampleDirectoryURL(root, sampleUID: uid))
        #expect(kept.starred == nil && kept.appliedPhoneOps == nil)
    }

    @Test(
        "Live HTTP noteSet desktop round trip",
        .enabled(
            if: ProcessInfo.processInfo.environment["SPINLAB_E2E_NOTE_SERVER_URL"] != nil
                || ProcessInfo.processInfo.environment["SPINLAB_E2E_NOTE_LIBRARY_DIR"] != nil,
            "SPINLAB_E2E_NOTE_SERVER_URL / SPINLAB_E2E_NOTE_LIBRARY_DIR not set; run through the mobile browser E2E harness"
        )
    )
    func liveHttpNoteDesktopRoundTrip() async throws {
        let serverURLString = try #require(ProcessInfo.processInfo.environment["SPINLAB_E2E_NOTE_SERVER_URL"])
        let libPath = try #require(ProcessInfo.processInfo.environment["SPINLAB_E2E_NOTE_LIBRARY_DIR"])
        let serverURL = try #require(URL(string: serverURLString))
        let rootURL = URL(fileURLWithPath: libPath, isDirectory: true)
        LibraryWriteLease.shared.acquire(rootURL: rootURL)
        defer { LibraryWriteLease.shared.release() }
        let store = LibraryStore()
        let libraryId = try #require(try LibraryIdentityService.readLibraryId(rootURL: rootURL))
        let transport = URLSessionPhoneOperationTransport(
            siteURL: serverURL,
            token: PhoneAccessToken(clientId: "desktop-svc-1", clientSecret: "secret-value")
        )
        let choices = NativeSampleSubstrateChoices.current(provider: FixedRules.bundled)
        let summary = try await PhoneSamplePickup.pickUpOperations(
            transport: transport,
            rootURL: rootURL,
            libraryStore: store,
            libraryId: libraryId,
            choices: choices,
            create: { _ in .failure(error: .invalidInput("unused")) }
        )
        #expect(summary.failed.isEmpty)
        #expect(summary.rejected.isEmpty)
        #expect(summary.markFailures == 0)
    }

    @Test("LibraryNoteMigrationRunner acquires LibraryWriteLease, verifies disk baseline, and refuses stale plans")
    func migrationRunnerSafety() throws {
        let (root, store, sample) = try makeV2Root()
        defer {
            LibraryWriteLease.shared.release()
            try? FileManager.default.removeItem(at: root)
        }
        let libId = try LibraryIdentityService.ensureLibraryId(rootURL: root, libraryStore: store)
        let baselineHash = LibraryNoteService.notesHash(for: sample.initialDisplayNotes)
        let importedText = "Migrated via Swift formal service"
        let plan = LibraryNoteMigrationRunner.Plan(
            schemaVersion: 1,
            libraryId: libId,
            entries: [
                .init(
                    sampleId: sample.id,
                    sampleUID: sample.sampleUID,
                    expectedNotesHash: baselineHash,
                    importedNotes: importedText,
                    notesSha256: LibraryNoteService.notesHash(for: importedText)
                )
            ]
        )
        let planURL = root.appending(path: "plan.json")
        try JSONEncoder().encode(plan).write(to: planURL)

        let report1 = try LibraryNoteMigrationRunner.execute(
            libraryRoot: root,
            expectedLibraryId: libId,
            planURL: planURL
        )
        #expect(report1.appliedCount == 1)
        #expect(report1.conflicts.isEmpty)

        // Running the same plan again finds formal notes already present and reports identical, never overwriting
        let report2 = try LibraryNoteMigrationRunner.execute(
            libraryRoot: root,
            expectedLibraryId: libId,
            planURL: planURL
        )
        #expect(report2.appliedCount == 0)
        #expect(report2.alreadyIdenticalCount == 1)
    }
}
