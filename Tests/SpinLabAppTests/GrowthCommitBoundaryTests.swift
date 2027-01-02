import Foundation
import Testing
@testable import SpinLabApp

/// Phase A fixtures for the shared Growth commit boundary on a synthetic V2 Library
/// (AC4/AC5 relation, idempotency, stale-edit and failure parts; AC6; AC10).
@Suite("Growth commit boundary (phase A)", .serialized)
struct GrowthCommitBoundaryTests {
    typealias Support = AssetTestSupport

    struct World {
        var root: URL
        var store: LibraryStore
        var a: LibrarySample
        var b: LibrarySample
        var c: LibrarySample
        var batch = "PN140"
        var uidA: String { a.sampleUID ?? a.id }
        var uidB: String { b.sampleUID ?? b.id }
        var uidC: String { c.sampleUID ?? c.id }
        func saveBatch(_ batch: LibraryBatch) throws {
            try store.batchRecords.save(in: batchJSON.deletingLastPathComponent()) { _ in batch }
        }

        func trashAndDelete(_ sample: LibrarySample) throws {
            let trashed = try store.moveSampleToTrash(sample: sample, rootURL: root)
            let uid = try #require(trashed.sampleUID)
            let service = LibraryAssetService(libraryStore: store)
            let plan = try service.planPermanentSampleDeletion(sampleUIDs: [uid], rootURL: root)
            let result = try service.commitPermanentSampleDeletion(plan: plan, operationID: "del-1", rootURL: root)
            #expect(result.sampleUIDs == [uid])
            #expect(!FileManager.default.fileExists(atPath: sampleJSON(uid).path))
        }

        var batchJSON: URL { root.appending(path: "records/batches/PN140/batch.json") }
        func sampleJSON(_ uid: String) -> URL { root.appending(path: "records/samples/\(uid)/sample.json") }
    }

    private func makeWorld() throws -> World {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Growth_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = LibraryStore()
        try store.initializeV2Library(at: root)
        return World(root: root, store: store,
                     a: try Support.makeSample(store: store, root: root, batch: "PN140"),
                     b: try Support.makeSample(store: store, root: root, batch: "PN140"),
                     c: try Support.makeSample(store: store, root: root, batch: "PN140"))
    }

    private func cleanup(_ w: World) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: w.batchJSON.deletingLastPathComponent().path)
        try? FileManager.default.removeItem(at: w.root)
    }

    private let sro: [GrowthRawField] = [
        GrowthRawField("material", "SRO"), GrowthRawField("growthTemperature", "700"), GrowthRawField("oxygenPressure", "100 mT"),
        GrowthRawField("frontEnergy", "60"), GrowthRawField("growthPulseCount", "2000"), GrowthRawField("growthDate", "2026-11-30")
    ]
    private let cobalt: [GrowthRawField] = [
        GrowthRawField("material", "Co"), GrowthRawField("sputterPower", "40 W"), GrowthRawField("filmThickness", "7"), GrowthRawField("growthDate", "2026-11-30")
    ]

    private func append(_ w: World, op: String, type: String = GrowthTypeID.pld, fields: [GrowthRawField]? = nil,
                        uids: [String], order: GrowthOrderCheck = .observedTail(nil)) throws -> GrowthCommitReceipt {
        try w.store.growth.commitGrowthAppend(
            GrowthAppendSubmission(operationID: op, batchID: w.batch, growthTypeID: type, fields: fields ?? (type == GrowthTypeID.pld ? sro : cobalt),
                                   sampleUIDs: uids, origin: .interactive, orderCheck: order),
            rootURL: w.root)
    }

    private func edit(_ w: World, op: String, growth: LibraryGrowth, based: String? = nil, fields: [GrowthRawField],
                      uids: [String]? = nil, confirmed: Bool = false, type: String? = nil) throws -> GrowthCommitReceipt {
        try w.store.growth.commitGrowthEdit(
            GrowthEditSubmission(operationID: op, batchID: w.batch, growthID: growth.id, basedOnFingerprint: based ?? growth.fingerprint,
                                 growthTypeID: type ?? growth.growthTypeId, fields: fields, sampleUIDs: uids ?? growth.sampleUIDs,
                                 confirmedParticipantChange: confirmed, origin: .interactive),
            rootURL: w.root)
    }

    private func record(_ w: World, store: LibraryStore? = nil) throws -> GrowthBatchRecord {
        try (store ?? w.store).growth.loadGrowthRecord(batchID: w.batch, rootURL: w.root)
    }

    // MARK: AC4 relation

    @Test("A/B/C share one SRO growth; Co is added for A/B only: one new Growth, C untouched, same after restart")
    func sharedAndAppendedGrowth() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let first = try append(w, op: "op-1", uids: [w.uidA, w.uidB, w.uidC])
        #expect(!first.replayed && first.index == 0)
        let second = try append(w, op: "op-2", type: GrowthTypeID.sputtering, uids: [w.uidA, w.uidB], order: .observedTail(first.growth.id))
        #expect(second.index == 1)

        let reread = try record(w, store: LibraryStore())   // restart: a fresh store reads only disk
        #expect(reread.schemaVersion == 1 && reread.growths.count == 2)
        #expect(reread.growths.map(\.growthTypeId) == ["pld", "sputtering"])
        #expect(reread.layers(forSampleUID: w.uidA).map(\.id) == [first.growth.id, second.growth.id])
        #expect(reread.layers(forSampleUID: w.uidB).map(\.id) == [first.growth.id, second.growth.id])
        #expect(reread.layers(forSampleUID: w.uidC).map(\.id) == [first.growth.id])
        // parameters live once, with canonical units and types
        let stored = reread.growths[0]
        #expect(stored.parameters["oxygenPressure"] == .double(100) && stored.parameters["growthPulseCount"] == .integer(2000))
        #expect(stored.parameters["material"] == .text("SRO") && stored.occurredOn == "2026-11-30")
        #expect(reread.growths[1].parameters["filmThickness"] == .double(7) && reread.growths[1].parameters["oxygenPressure"] == nil)
        #expect(stored.rulesVersion == GrowthRules.builtin.version && stored.recordedAt <= stored.updatedAt)
        // Sample identity/ownership data is not touched by appending a layer
        let sampleData = try Data(contentsOf: w.sampleJSON(w.uidC))
        _ = try append(w, op: "op-3", type: GrowthTypeID.sputtering, uids: [w.uidA], order: .observedTail(second.growth.id))
        #expect(try Data(contentsOf: w.sampleJSON(w.uidC)) == sampleData)
    }

    @Test("Same-day growths keep their array order after restart; occurredOn never reorders")
    func sameDayOrderSurvivesRestart() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let g1 = try append(w, op: "o1", uids: [w.uidA])
        let g2 = try append(w, op: "o2", type: GrowthTypeID.sputtering, uids: [w.uidA], order: .observedTail(g1.growth.id))
        // Editing g1's date later than g2's must not move it.
        _ = try edit(w, op: "e1", growth: g1.growth, fields: sro.filter { $0.key != "growthDate" } + [GrowthRawField("growthDate", "2026-12-24")])
        let ids = try record(w, store: LibraryStore()).growths.map(\.id)
        #expect(ids == [g1.growth.id, g2.growth.id])
    }

    // MARK: Identity, idempotency

    @Test("Replaying the same request writes nothing and never adds a second Growth; a reused operation ID with another payload is refused")
    func appendIsIdempotent() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let first = try append(w, op: "dup", uids: [w.uidA, w.uidB])
        let bytes = try Data(contentsOf: w.batchJSON)
        let again = try append(w, op: "dup", uids: [w.uidA, w.uidB], order: .observedTail(nil))
        #expect(again.replayed && again.growth.id == first.growth.id)
        #expect(try Data(contentsOf: w.batchJSON) == bytes)
        #expect(try record(w).growths.count == 1)
        #expect(throws: GrowthCommitError.operationConflict("dup")) { try append(w, op: "dup", uids: [w.uidA]) }
        #expect(first.growth.id == LibraryGrowthStore.deterministicGrowthID(batchID: "PN140", operationID: "dup"))
    }

    // MARK: Target validation

    @Test("Invalid targets are refused before any write: none, duplicates, unknown, other Batch, Trash")
    func targetValidation() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let other = try Support.makeSample(store: w.store, root: w.root, batch: "PN141")
        let otherUID = other.sampleUID ?? other.id
        let before = try Data(contentsOf: w.batchJSON)

        #expect(throws: GrowthCommitError.noParticipants) { try append(w, op: "t0", uids: []) }
        #expect(throws: GrowthCommitError.duplicateSampleUIDs([w.uidA])) { try append(w, op: "t1", uids: [w.uidA, w.uidB, w.uidA]) }
        #expect(throws: GrowthCommitError.sampleNotFound("smp_missing")) { try append(w, op: "t2", uids: ["smp_missing"]) }
        #expect(throws: GrowthCommitError.sampleNotInBatch(sampleUID: otherUID, batchID: "PN140")) { try append(w, op: "t3", uids: [w.uidA, otherUID]) }
        _ = try w.store.moveSampleToTrash(sample: w.c, rootURL: w.root)
        #expect(throws: GrowthCommitError.sampleTrashed(w.uidC)) { try append(w, op: "t4", uids: [w.uidA, w.uidC]) }
        #expect(throws: GrowthCommitError.batchNotFound("PN999")) {
            try w.store.growth.commitGrowthAppend(GrowthAppendSubmission(operationID: "t5", batchID: "PN999", growthTypeID: "pld", fields: sro, sampleUIDs: [w.uidA],
                                                                  origin: .interactive, orderCheck: .acknowledged), rootURL: w.root)
        }
        #expect(try Data(contentsOf: w.batchJSON) == before)
    }

    @Test("Invalid parameters are refused before any write and report every issue")
    func validationFailureWritesNothing() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let before = try Data(contentsOf: w.batchJSON)
        do {
            _ = try append(w, op: "bad", fields: [GrowthRawField("growthPulseCount", "2000.5"), GrowthRawField("oxygenPressure", "nan")], uids: [w.uidA])
            Issue.record("expected validation failure")
        } catch GrowthCommitError.validation(let issues) {
            let kinds = ["must be a whole number", "must be a finite number", "is required for Growth Type"]
            for kind in kinds { #expect(issues.contains { $0.detail.contains(kind) }, "\(kind): \(issues)") }
            #expect(issues.allSatisfy { issue in kinds.contains { issue.detail.contains($0) } }, "\(issues)")
        }
        #expect(try Data(contentsOf: w.batchJSON) == before)
        #expect(try record(w).growths.isEmpty)
    }

    // MARK: Order

    @Test("Add Layer arriving after later growths already involve its targets is refused, not silently ordered")
    func delayedAddLayerOrder() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let g1 = try append(w, op: "g1", uids: [w.uidA, w.uidB])
        let g2 = try append(w, op: "g2", type: GrowthTypeID.sputtering, uids: [w.uidA], order: .observedTail(g1.growth.id))
        // A request made when the tail was g1 (delayed phone submission), targeting A, who now has g2.
        #expect(throws: GrowthCommitError.orderUncertain(laterGrowthIDs: [g2.growth.id])) {
            try append(w, op: "late", type: GrowthTypeID.sputtering, uids: [w.uidA], order: .observedTail(g1.growth.id))
        }
        // The same stale view targeting only B is unaffected by g2, so it is accepted.
        #expect(try append(w, op: "late-b", type: GrowthTypeID.sputtering, uids: [w.uidB], order: .observedTail(g1.growth.id)).index == 2)
        // After explicit confirmation of the real order it is accepted.
        #expect(try append(w, op: "late-ack", type: GrowthTypeID.sputtering, uids: [w.uidA], order: .acknowledged).index == 3)
        #expect(throws: GrowthCommitError.unknownOrderBasis("grw_nope")) {
            try append(w, op: "x", uids: [w.uidA], order: .observedTail("grw_nope"))
        }
    }

    // MARK: Edit

    @Test("Edit corrects values in place (identity, position, one Growth), and a repeated request does not apply twice")
    func editCorrectsInPlace() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let g1 = try append(w, op: "g1", uids: [w.uidA, w.uidB])
        let changed = sro.map { $0.key == "growthTemperature" ? GrowthRawField("growthTemperature", "650") : $0 }
        let edited = try edit(w, op: "e1", growth: g1.growth, fields: changed)
        #expect(edited.growth.id == g1.growth.id && edited.index == 0 && !edited.replayed)
        #expect(edited.growth.parameters["growthTemperature"] == .double(650))
        #expect(edited.growth.fingerprint != g1.growth.fingerprint)
        #expect(edited.growth.recordedAt == g1.growth.recordedAt)

        let bytes = try Data(contentsOf: w.batchJSON)
        let replay = try edit(w, op: "e1", growth: g1.growth, fields: changed)   // same request, based on the old view
        #expect(replay.replayed && replay.growth == edited.growth)
        #expect(try Data(contentsOf: w.batchJSON) == bytes)
        #expect(throws: GrowthCommitError.operationConflict("e1")) {
            try edit(w, op: "e1", growth: g1.growth, fields: changed.map { $0.key == "oxygenPressure" ? GrowthRawField("oxygenPressure", "5") : $0 })
        }
        #expect(try record(w).growths.count == 1)
    }

    @Test("Stale edits are refused for every editable field, leave the newer value, and name the current fingerprint")
    func staleEditsAreRefused() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let g1 = try append(w, op: "g1", uids: [w.uidA, w.uidB])
        // Fingerprint is sensitive to each editable aspect.
        let variants: [LibraryGrowth] = [
            { var g = g1.growth; g.occurredOn = "2026-12-01"; return g }(),
            { var g = g1.growth; g.growthTypeId = "sputtering"; return g }(),
            { var g = g1.growth; g.parameters["oxygenPressure"] = .double(101); return g }(),
            { var g = g1.growth; g.sampleUIDs = [w.uidA]; return g }(),
            { var g = g1.growth; g.sampleUIDs = [w.uidB, w.uidA]; return g }()
        ]
        #expect(Set(variants.map(\.fingerprint) + [g1.growth.fingerprint]).count == variants.count + 1)

        let desktop = sro.map { $0.key == "oxygenPressure" ? GrowthRawField("oxygenPressure", "120") : $0 }
        let newer = try edit(w, op: "desktop", growth: g1.growth, fields: desktop)
        #expect(throws: GrowthCommitError.staleEdit(currentFingerprint: newer.growth.fingerprint)) {
            try edit(w, op: "phone", growth: g1.growth, fields: sro.map { $0.key == "growthTemperature" ? GrowthRawField("growthTemperature", "500") : $0 })
        }
        let stored = try record(w).growths[0]
        #expect(stored.parameters["oxygenPressure"] == .double(120) && stored.parameters["growthTemperature"] == .double(700))
        // After reviewing the current values the user can re-submit on top of them.
        #expect(try edit(w, op: "phone-2", growth: stored, fields: desktop.map { $0.key == "growthTemperature" ? GrowthRawField("growthTemperature", "500") : $0 }).growth.parameters["growthTemperature"] == .double(500))
    }

    @Test("Re-selecting participants needs confirmation, re-derives layers, keeps one live Sample, and never moves measurement ownership")
    func editParticipants() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let g1 = try append(w, op: "g1", uids: [w.uidA, w.uidB])
        let cBytes = try Data(contentsOf: w.sampleJSON(w.uidC))
        let bBytes = try Data(contentsOf: w.sampleJSON(w.uidB))

        #expect(throws: GrowthCommitError.participantChangeNeedsConfirmation(added: [w.uidC], removed: [w.uidB])) {
            try edit(w, op: "p0", growth: g1.growth, fields: sro, uids: [w.uidA, w.uidC])
        }
        let moved = try edit(w, op: "p1", growth: g1.growth, fields: sro, uids: [w.uidA, w.uidC], confirmed: true)
        #expect(moved.growth.sampleUIDs == [w.uidA, w.uidC])
        let rec = try record(w)
        #expect(rec.layers(forSampleUID: w.uidB).isEmpty && rec.layers(forSampleUID: w.uidC).count == 1)
        #expect(try Data(contentsOf: w.sampleJSON(w.uidC)) == cBytes && Data(contentsOf: w.sampleJSON(w.uidB)) == bBytes)

        // validity of the new set
        #expect(throws: GrowthCommitError.noParticipants) { try edit(w, op: "p2", growth: moved.growth, fields: sro, uids: [], confirmed: true) }
        #expect(throws: GrowthCommitError.duplicateSampleUIDs([w.uidA])) { try edit(w, op: "p3", growth: moved.growth, fields: sro, uids: [w.uidA, w.uidA], confirmed: true) }
        #expect(throws: GrowthCommitError.sampleNotFound("smp_ghost")) { try edit(w, op: "p4", growth: moved.growth, fields: sro, uids: [w.uidA, "smp_ghost"], confirmed: true) }
        _ = try w.store.moveSampleToTrash(sample: w.b, rootURL: w.root)
        #expect(throws: GrowthCommitError.sampleTrashed(w.uidB)) { try edit(w, op: "p5", growth: moved.growth, fields: sro, uids: [w.uidA, w.uidB], confirmed: true) }
    }

    @Test("An Edit that changes participants must leave at least one live Sample; a parameter-only Edit has no such rule")
    func editNeedsLiveParticipant() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let g1 = try append(w, op: "g1", uids: [w.uidA, w.uidB])
        _ = try w.store.moveSampleToTrash(sample: w.a, rootURL: w.root)
        _ = try w.store.moveSampleToTrash(sample: w.b, rootURL: w.root)
        // parameter-only correction still works while every participant is in Trash
        let fixed = try edit(w, op: "param", growth: g1.growth, fields: sro.map { $0.key == "frontEnergy" ? GrowthRawField("frontEnergy", "55") : $0 })
        #expect(fixed.growth.parameters["frontEnergy"] == .double(55))
        // dropping to only a trashed Sample is refused
        #expect(throws: GrowthCommitError.noLiveParticipantRemains) { try edit(w, op: "drop", growth: fixed.growth, fields: sro, uids: [w.uidA], confirmed: true) }
        // adding a live Sample is fine
        #expect(try edit(w, op: "add", growth: fixed.growth, fields: sro, uids: [w.uidA, w.uidB, w.uidC], confirmed: true).growth.sampleUIDs.count == 3)
    }

    // MARK: Trash / restore / permanent delete (AC10)

    @Test("Trash, restore and permanent delete never change a Growth; deleted Samples remain as tombstone UIDs")
    func deletionAndRestoreProtection() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let g1 = try append(w, op: "g1", uids: [w.uidA, w.uidB, w.uidC])
        let batchBytes = try Data(contentsOf: w.batchJSON)

        let trashed = try w.store.moveSampleToTrash(sample: w.a, rootURL: w.root)
        #expect(try Data(contentsOf: w.batchJSON) == batchBytes)
        #expect(w.store.growth.growthParticipantStates(of: g1.growth, batchID: w.batch, rootURL: w.root)[w.uidA] == .trashed)
        // a trashed Sample is not a target for new Growths
        #expect(throws: GrowthCommitError.sampleTrashed(w.uidA)) { try append(w, op: "g2", uids: [w.uidA], order: .acknowledged) }

        // a Growth created while A was in Trash is not applied to A on restore
        let g2 = try append(w, op: "g3", type: GrowthTypeID.sputtering, uids: [w.uidB], order: .acknowledged)
        _ = try w.store.restoreSampleFromTrash(sample: trashed, rootURL: w.root)
        let afterRestore = try record(w)
        #expect(afterRestore.layers(forSampleUID: w.uidA).map(\.id) == [g1.growth.id])
        #expect(!(afterRestore.growths.last?.sampleUIDs.contains(w.uidA) ?? true))
        #expect(w.store.growth.growthParticipantStates(of: g1.growth, batchID: w.batch, rootURL: w.root)[w.uidA] == .live)

        // permanent delete: sample gone, UID kept as a tombstone, Growth intact and still readable after restart
        try w.trashAndDelete(w.c)
        let restarted = LibraryStore()
        let rec = try record(w, store: restarted)
        #expect(rec.growths[0].sampleUIDs == [w.uidA, w.uidB, w.uidC] && rec.growths.count == 2)
        #expect(restarted.growth.growthParticipantStates(of: rec.growths[0], batchID: w.batch, rootURL: w.root)[w.uidC] == .deleted)
        #expect(throws: GrowthCommitError.sampleNotFound(w.uidC)) { try append(w, op: "g4", uids: [w.uidC], order: .acknowledged) }
        _ = g2
    }

    @Test("A Growth whose participants are all deleted can still be shown and have its parameters corrected")
    func allParticipantsDeleted() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let g1 = try append(w, op: "g1", uids: [w.uidA])
        try w.trashAndDelete(w.a)
        let fixed = try edit(w, op: "e", growth: g1.growth, fields: sro.map { $0.key == "frontEnergy" ? GrowthRawField("frontEnergy", "42") : $0 })
        #expect(fixed.growth.parameters["frontEnergy"] == .double(42) && fixed.growth.sampleUIDs == [w.uidA])
    }

    // MARK: AC6 / AC10 bypass and whole-object overwrite

    @Test("A stale LibraryBatch copy saved as a whole object cannot erase Growths; unknown top-level fields survive")
    func staleBatchCopyCannotEraseGrowths() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        // an unknown field written by a newer/other component
        var object = try JSONSerialization.jsonObject(with: Data(contentsOf: w.batchJSON)) as! [String: Any]
        object["futureField"] = ["keep": "me", "n": 3]
        try JSONSerialization.data(withJSONObject: object).write(to: w.batchJSON)

        let stale = try #require(w.store.decodeBatch(from: w.batchJSON))      // held by a view/service before the commit
        let g1 = try append(w, op: "g1", uids: [w.uidA, w.uidB])

        var edited = stale
        edited.displayName = "Renamed by a stale editor"
        try w.saveBatch(edited)

        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: w.batchJSON)) as! [String: Any]
        #expect(after["displayName"] as? String == "Renamed by a stale editor")
        #expect((after["futureField"] as? [String: Any])?["keep"] as? String == "me")
        #expect(after[LibraryGrowthStore.growthSchemaKey] as? Int == 1)
        let rec = try record(w, store: LibraryStore())
        #expect(rec.growths == [g1.growth])
    }

    @Test("Once a Batch uses Growth records, the old Batch-level growth numerics cannot be written; other Batch edits still work")
    func legacyGrowthNumericsAreClosed() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        var batch = try #require(w.store.decodeBatch(from: w.batchJSON))
        // before adoption the legacy write still works (V2 behaviour unchanged)
        batch.numericTags["氧压"] = 100
        try w.saveBatch(batch)
        #expect(try #require(w.store.decodeBatch(from: w.batchJSON)).numericTags["氧压"] == 100)

        _ = try append(w, op: "g1", uids: [w.uidA])
        var tampered = try #require(w.store.decodeBatch(from: w.batchJSON))
        tampered.numericTags["氧压"] = 999
        let before = try Data(contentsOf: w.batchJSON)
        #expect(throws: LibraryDrawerError.growthContractBatchRejectsLegacyWrite(batchId: "PN140")) { try w.saveBatch(tampered) }
        #expect(try Data(contentsOf: w.batchJSON) == before)

        var renamed = try #require(w.store.decodeBatch(from: w.batchJSON))
        renamed.displayName = "ok"
        try w.saveBatch(renamed)
        #expect(try record(w).growths.count == 1)
    }

    @Test("A whole-record save never overwrites a corrupt batch.json")
    func saveRefusesCorruptBatch() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        _ = try append(w, op: "g1", uids: [w.uidA])
        let batch = try #require(w.store.decodeBatch(from: w.batchJSON))
        try Data("{ not json".utf8).write(to: w.batchJSON)
        #expect(throws: BatchRecordError.self) { try w.saveBatch(batch) }
        #expect(try Data(contentsOf: w.batchJSON) == Data("{ not json".utf8))
    }

    @Test("Result / Notes / Sample metadata writes leave Growths and identity untouched")
    func unrelatedSampleWritesKeepGrowths() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let g1 = try append(w, op: "g1", uids: [w.uidA])
        var sample = try #require(w.store.decodeSample(from: w.sampleJSON(w.uidA)))
        sample.notes = "note written on the Sample page"
        sample.numericTags["氧压"] = 1
        try w.store.updateSample(sample, rootURL: w.root)
        #expect(try record(w).growths == [g1.growth])
        #expect(try #require(w.store.decodeSample(from: w.sampleJSON(w.uidA))).sampleUID == w.uidA)
    }

    // MARK: Failure and fail-closed

    @Test("A failed write leaves no partial Growth and the same request succeeds once the cause is gone")
    func failedWriteLeavesNothing() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let dir = w.batchJSON.deletingLastPathComponent()
        let before = try Data(contentsOf: w.batchJSON)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        var failed = false
        do { _ = try append(w, op: "retry", uids: [w.uidA]) } catch { failed = true }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        #expect(failed)
        #expect(try Data(contentsOf: w.batchJSON) == before)
        #expect(try record(w).growths.isEmpty)
        let ok = try append(w, op: "retry", uids: [w.uidA])
        let count = try record(w).growths.count
        #expect(!ok.replayed && count == 1)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != "batch.json" }
        #expect(leftovers.isEmpty, Comment(rawValue: "no stray temp files: \(leftovers)"))
    }

    @Test("Unreadable, future-schema or inconsistent Growth data is never overwritten")
    func failClosedOnUnknownData() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        _ = try append(w, op: "g1", uids: [w.uidA])
        let original = try Data(contentsOf: w.batchJSON)
        var object = try JSONSerialization.jsonObject(with: original) as! [String: Any]

        object[LibraryGrowthStore.growthSchemaKey] = 2
        try JSONSerialization.data(withJSONObject: object).write(to: w.batchJSON)
        let future = try Data(contentsOf: w.batchJSON)
        #expect(throws: GrowthCommitError.unsupportedGrowthSchema(found: 2, supported: 1)) { try append(w, op: "g2", uids: [w.uidB], order: .acknowledged) }
        #expect(try Data(contentsOf: w.batchJSON) == future)

        object[LibraryGrowthStore.growthSchemaKey] = 1
        object[LibraryGrowthStore.growthsKey] = [["id": "grw_broken"]]
        try JSONSerialization.data(withJSONObject: object).write(to: w.batchJSON)
        let broken = try Data(contentsOf: w.batchJSON)
        #expect(throws: GrowthCommitError.batchUnreadable("PN140")) { try append(w, op: "g3", uids: [w.uidB], order: .acknowledged) }
        #expect(try Data(contentsOf: w.batchJSON) == broken)

        object.removeValue(forKey: LibraryGrowthStore.growthSchemaKey)
        try JSONSerialization.data(withJSONObject: object).write(to: w.batchJSON)
        #expect(throws: GrowthCommitError.batchUnreadable("PN140")) { try append(w, op: "g4", uids: [w.uidB], order: .acknowledged) }
    }

    @Test("A V1 Library refuses Growth reads and writes")
    func v1LibraryIsUntouched() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_GrowthV1_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "batches"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore()
        let submission = GrowthAppendSubmission(operationID: "v1", batchID: "PN1", growthTypeID: "pld", fields: sro, sampleUIDs: ["smp_x"],
                                                origin: .interactive, orderCheck: .acknowledged)
        #expect(throws: LibraryLayoutError.legacyLibrary) { try store.growth.commitGrowthAppend(submission, rootURL: root) }
        #expect(throws: LibraryLayoutError.legacyLibrary) { try store.growth.loadGrowthRecord(batchID: "PN1", rootURL: root) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["batches"])
    }

    @Test("Historical (Registry-style) input commits through the same boundary, keeps raw text, and records default sources")
    func historicalInputThroughSameBoundary() throws {
        let w = try makeWorld(); defer { cleanup(w) }
        let receipt = try w.store.growth.commitGrowthAppend(
            GrowthAppendSubmission(
                operationID: "reg-1", batchID: w.batch, growthTypeID: GrowthTypeID.pld,
                fields: [GrowthRawField("氧压", "100mT"), GrowthRawField("能量", "镜前60mJ，激光252mJ (22.1kV)"), GrowthRawField("厚度", "2000 ps"),
                         GrowthRawField("预打/生长次数", "1000/2000"), GrowthRawField("靶机距", "58"), GrowthRawField("备注列", "原文保留")],
                sampleUIDs: [w.uidA], origin: .historical(pldConventions: true), orderCheck: .observedTail(nil)),
            rootURL: w.root)
        let g = try record(w, store: LibraryStore()).growths[0]
        #expect(g == receipt.growth)
        #expect(g.parameters["oxygenPressure"] == .double(100) && g.parameters["sampleHeight"] == .double(58))
        #expect(g.parameters["frontEnergy"] == .double(60) && g.parameters["laserOutputEnergy"] == .double(252) && g.parameters["laserVoltage"] == .double(22.1))
        #expect(g.parameters["growthPulseCount"] == .integer(2000))
        #expect(g.parameters["attenuator"] == .boolean(false) && g.provenance["attenuator"]?.rule == GrowthNormalizer.attenuatorRule)
        #expect(g.provenance["oxygenPressure"]?.raw == "100mT")
        #expect(g.pending == [GrowthPendingItem(key: "备注列", raw: "原文保留", reason: .unrecognizedField)])
    }
}
