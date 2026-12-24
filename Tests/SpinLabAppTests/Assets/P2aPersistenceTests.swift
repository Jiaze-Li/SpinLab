import Foundation
import Testing
@testable import SpinLabApp

/// Task 11 P2a AC4: schema upgrades, request binding and replay, duplicate blocking, the amendment
/// lock, fault recovery and deletion. Isolated synthetic Libraries only.
@Suite("P2a persistence, replay and protection")
struct P2aPersistenceTests {
    typealias P = P2a

    private let mapped = [P2a.ppmsProfile()]

    private func edited() -> [String] { [P2a.ppmsProfile(version: 2)] }

    private func datasetCount(_ e: P.Env) throws -> Int { try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") }

    private func text(_ e: P.Env, _ sql: String) throws -> String? {
        let db = try #require(try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false))
        return try db.query(sql).first?.string("value")
    }

    private func mismatch(_ op: String) -> LibraryAssetError { .operationRequestMismatch(op) }

    @Test("A schema 3 library upgrades to 5 in one step and keeps its Datasets and receipts")
    func schema3To4() throws {
        let e = try P.makeEnv(profiles: mapped, enabled: []); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        let first = try P.standardize(e, source, op: "old-op")
        do {
            let db = try #require(try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false))
            for column in ["mapping_id", "mapping_hash", "context_digest", "device_scope"] {
                try db.execute("ALTER TABLE standardization_outcome DROP COLUMN \(column);")
            }
            try db.execute("ALTER TABLE asset_dependencies DROP COLUMN slice_key;")
            try db.execute("DROP TRIGGER trg_sample_attachments_kind;")
            try db.execute("DROP TABLE sample_attachments;")
            try db.execute("UPDATE schema_meta SET value = '3' WHERE key = 'schema_version';")
        }
        #expect(throws: LibraryAssetError.self) { _ = try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false) }
        _ = try e.service.recoverPendingOperations(rootURL: e.root)
        #expect(try text(e, "SELECT value FROM schema_meta WHERE key = 'schema_version';") == "6")
        // The pre-upgrade operation record has no mapping fields and still replays.
        #expect(try P.standardize(e, source, op: "old-op") == first)
        #expect(!(try P.resolve(e, first.datasetIDs[0]).isSemanticallyMapped))
        #expect(try datasetCount(e) == 1)
    }

    @Test("A committed operation replays its receipt; changed rules or context are an explicit mismatch")
    func replayBinding() throws {
        let e = try P.makeEnv(profiles: mapped); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        let first = try P.standardize(e, source, op: "m1")
        #expect(try P.standardize(e, source, op: "m1") == first)
        #expect(throws: mismatch("m1")) { try P.standardize(e, source, op: "m1", profile: "rt_ppms") }
        try P.write(e, profiles: edited())
        #expect(throws: mismatch("m1")) { try P.standardize(e, source, op: "m1") }
        // A new operation under changed rules neither replaces nor duplicates the Dataset.
        #expect(throws: LibraryAssetError.alreadyStandardizedWithDifferentMapping(source)) { try P.standardize(e, source, op: "m2") }
        try P.removeBook(e)
        #expect(try P.standardize(e, source, op: "m1") == first)
        #expect(throws: LibraryAssetError.alreadyStandardizedWithDifferentMapping(source)) { try P.standardize(e, source, op: "m3") }
        try P.write(e, profiles: mapped)
        // Same rules and context under a new operation: the existing result, not a second one.
        #expect(try P.standardize(e, source, op: "m4").datasetIDs == first.datasetIDs)
        #expect(try datasetCount(e) == 1)
        #expect(try text(e, "SELECT state AS value FROM standardization_outcome;") == "standardized")
    }

    @Test("A faithful Dataset is not re-standardized through a mapping, and a mapped one not through the faithful route")
    func noCrossRoute() throws {
        let e = try P.makeEnv(profiles: mapped, enabled: []); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        let v1 = try P.standardize(e, source)
        e.service.mappingConfiguration.enabledWorkflows = ["RT"]
        #expect(throws: LibraryAssetError.alreadyStandardizedWithDifferentMapping(source)) { try P.standardize(e, source) }
        let other = try P.ingest(e, uid: e.s.uidB)
        let v2 = try P.standardize(e, other)
        e.service.mappingConfiguration.enabledWorkflows = []
        #expect(throws: LibraryAssetError.alreadyStandardizedWithDifferentMapping(other)) { try P.standardize(e, other) }
        #expect(v1.datasetIDs != v2.datasetIDs)
        #expect(try datasetCount(e) == 2)
    }

    @Test("An operation answered by the existing Dataset keeps its own receipt and stays bound to its request")
    func existingResultReceipt() throws {
        let e = try P.makeEnv(profiles: mapped); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        let other = try P.ingest(e, uid: e.s.uidB)
        let first = try P.standardize(e, source, op: "r1")
        try e.service.recordFollowup(standardizeOperationID: "never-run", sourceID: source, kind: "auto_plot", requestJSON: "{}", rootURL: e.root)
        #expect(try P.standardize(e, source, op: "r2") == first)
        #expect(try P.count(e, "SELECT 1 AS x FROM asset_operations WHERE operation_id = 'r2' AND state = 'committed';") == 1)
        #expect(try P.count(e, "SELECT 1 AS x FROM coordinator_followup WHERE state = 'pending';") == 0)
        #expect(try P.standardize(e, source, op: "r2") == first)
        #expect(throws: mismatch("r2")) { try P.standardize(e, other, op: "r2") }
        #expect(throws: mismatch("r2")) { try P.standardize(e, source, op: "r2", profile: "rt_ppms") }
        try P.write(e, profiles: edited())
        #expect(throws: mismatch("r2")) { try P.standardize(e, source, op: "r2") }
        try P.removeBook(e)
        #expect(try P.standardize(e, source, op: "r2") == first)
        #expect(try datasetCount(e) == 1)
    }

    @Test("A refusal is retried by a new operation once the book is fixed; the old operation keeps its answer or mismatches")
    func refusalThenRetry() throws {
        let e = try P.makeEnv(profiles: []); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        let refused = try P.standardize(e, source, op: "r1")
        #expect(try P.standardize(e, source, op: "r1") == refused)
        try P.write(e, profiles: mapped)
        #expect(throws: mismatch("r1")) { try P.standardize(e, source, op: "r1") }
        #expect(try P.standardize(e, source, op: "r2").datasetIDs.count == 1)
    }

    @Test("A crash at each commit boundary leaves no half Dataset, and the retry uses the bound rules",
          arguments: [AssetFaultPoint.standardizeAfterWritten, .standardizeBeforeCommit, .standardizeAfterCommit])
    func crashRecovery(point: AssetFaultPoint) throws {
        let e = try P.makeEnv(profiles: mapped); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        e.service.faultHook = { if $0 == point { throw P.T.Crash() } }
        #expect(throws: P.T.Crash.self) { try P.standardize(e, source, op: "c1") }
        e.service.faultHook = nil
        _ = try e.service.recoverPendingOperations(rootURL: e.root)
        let committed = point == .standardizeAfterCommit
        #expect(try datasetCount(e) == (committed ? 1 : 0))
        let original = try P.ppmsHash()
        try P.write(e, profiles: edited())
        if committed {
            #expect(throws: mismatch("c1")) { try P.standardize(e, source, op: "c1") }
            return
        }
        // Interrupted before commit: completed from the snapshot, not from the edited book.
        let result = try P.standardize(e, source, op: "c1")
        guard case let .standardized(dataset) = try P.resolve(e, try #require(result.datasetIDs.first)).table else { Issue.record("not v2"); return }
        #expect(dataset.mappingProvenance.profileVersion == 1 && dataset.mappingProvenance.profileContentHash == original)
        #expect(try datasetCount(e) == 1)
    }

    @Test("An interrupted operation whose context changed is a mismatch; a newer operation discards its old follow-up")
    func staleFollowup() throws {
        let e = try P.makeEnv(profiles: mapped); defer { P.cleanup(e) }
        let source = try P.ingest(e, channels: nil)
        e.service.faultHook = { if $0 == .standardizeBeforeCommit { throw P.T.Crash() } }
        // channel_unconfirmed is recorded without staging, so interrupt a run that has channels.
        _ = try e.service.amendSourceContext(sourceID: source, operationID: "ch", changes: SourceContextAmendment(effectiveChannels: [EffectiveChannel(id: "ch2")]), rootURL: e.root)
        #expect(throws: P.T.Crash.self) { try P.standardize(e, source, op: "i1") }
        e.service.faultHook = nil
        try e.service.recordFollowup(standardizeOperationID: "i1", sourceID: source, kind: "auto_plot", requestJSON: "{}", rootURL: e.root)
        #expect(try P.standardize(e, source, op: "i2").datasetIDs.count == 1)
        #expect(try P.count(e, "SELECT 1 AS x FROM coordinator_followup WHERE state = 'pending';") == 0)
        #expect(try datasetCount(e) == 1)
    }

    @Test("A Source-only file: a fallback guess can be replaced by the user, and an empty channel list stays unconfirmed")
    func sourceOnlySupplement() throws {
        let e = try P.makeEnv(profiles: mapped); defer { P.cleanup(e) }
        let source = try P.ingest(e, origin: .fallback, channels: [])
        #expect(try e.service.effectiveChannels(sourceID: source, rootURL: e.root) == nil)
        guard case .notStandardized("mapping_missing", _) = try P.standardize(e, source, op: "g1") else { Issue.record("expected refusal"); return }
        _ = try e.service.amendSourceContext(
            sourceID: source, operationID: "fix",
            changes: SourceContextAmendment(workflowID: "RT", effectiveChannels: [EffectiveChannel(id: "ch2")]), rootURL: e.root
        )
        #expect(try e.service.sourceContext(sourceID: source, rootURL: e.root)?.workflowOrigin == .manual)
        #expect(try P.standardize(e, source, op: "g2").datasetIDs.count == 1)
    }

    /// Every refused change leaves context, channels, history and revision exactly as they were.
    private func expectLocked(_ e: P.Env, source: String, dataset: String, changes: [SourceContextAmendment]) throws {
        let before = try e.service.sourceContext(sourceID: source, rootURL: e.root)
        let channels = try e.service.effectiveChannels(sourceID: source, rootURL: e.root)
        for (index, change) in changes.enumerated() {
            #expect(throws: LibraryAssetError.contextCorrectionRequiresDatasetRevision(source)) {
                try e.service.amendSourceContext(sourceID: source, operationID: "a\(index)", changes: change, rootURL: e.root)
            }
        }
        #expect(try e.service.sourceContext(sourceID: source, rootURL: e.root) == before)
        #expect(try e.service.effectiveChannels(sourceID: source, rootURL: e.root) == channels)
        #expect(try P.count(e, "SELECT 1 AS x FROM context_amendment;") == 0)
        #expect(try P.resolve(e, dataset).identity.revision == 1)
        // The measurement time never changes how values are read.
        _ = try e.service.amendSourceContext(sourceID: source, operationID: "time", changes: SourceContextAmendment(measuredAt: "2026-11-01T10:00:00Z"), rootURL: e.root)
        #expect(try e.service.sourceContext(sourceID: source, rootURL: e.root)?.measuredAt == "2026-11-01T10:00:00Z")
    }

    @Test("An interrupted operation is refused when the context changed, or after a newer attempt was answered")
    func lateRetry() throws {
        let e = try P.makeEnv(profiles: mapped); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        e.service.faultHook = { if $0 == .standardizeBeforeCommit { throw P.T.Crash() } }
        #expect(throws: P.T.Crash.self) { try P.standardize(e, source, op: "c1") }
        e.service.faultHook = nil
        _ = try e.service.recoverPendingOperations(rootURL: e.root)
        try P.removeBook(e)
        guard case .notStandardized("mapping_book_unavailable", _) = try P.standardize(e, source, op: "c2") else { Issue.record("expected refusal"); return }
        try P.write(e, profiles: mapped)
        #expect(throws: mismatch("c1")) { try P.standardize(e, source, op: "c1") }
        #expect(try datasetCount(e) == 0)

        let other = try P.ingest(e, uid: e.s.uidB, channels: nil)
        _ = try e.service.amendSourceContext(sourceID: other, operationID: "ch", changes: SourceContextAmendment(effectiveChannels: [EffectiveChannel(id: "ch2")]), rootURL: e.root)
        e.service.faultHook = { if $0 == .standardizeBeforeCommit { throw P.T.Crash() } }
        #expect(throws: P.T.Crash.self) { try P.standardize(e, other, op: "d1") }
        e.service.faultHook = nil
        _ = try e.service.recoverPendingOperations(rootURL: e.root)
        _ = try e.service.amendSourceContext(sourceID: other, operationID: "cond", changes: SourceContextAmendment(conditions: ["temperature": "10K"]), rootURL: e.root)
        #expect(throws: mismatch("d1")) { try P.standardize(e, other, op: "d1") }
        #expect(try datasetCount(e) == 0)
    }

    @Test("A mapped Dataset survives Sample trash and restore, and a permanent Sample deletion plan includes it")
    func sampleTrashAndDeletion() throws {
        let e = try P.makeEnv(profiles: mapped); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        let id = try #require(try P.standardize(e, source).datasetIDs.first)
        let trashed = try e.s.store.moveSampleToTrash(sample: e.s.sampleA, rootURL: e.root)
        #expect(throws: LibraryAssetError.self) { try P.resolve(e, id) }
        #expect(throws: LibraryAssetError.contextCorrectionRequiresDatasetRevision(source)) {
            try e.service.amendSourceContext(sourceID: source, operationID: "t", changes: SourceContextAmendment(conditions: ["temperature": "10K"]), rootURL: e.root)
        }
        _ = try e.s.store.restoreSampleFromTrash(sample: trashed, rootURL: e.root)
        #expect(try P.longitudinalResistance(try P.resolve(e, id)) == ["ch2": [10, 20, 30]])
        let sample = try #require(e.service.activeSample(e.s.uidA, rootURL: e.root))
        _ = try e.s.store.moveSampleToTrash(sample: sample, rootURL: e.root)
        let plan = try e.service.planPermanentSampleDeletion(sampleUIDs: [e.s.uidA], rootURL: e.root)
        #expect(plan.assetsToDelete.contains(source) && plan.assetsToDelete.contains(id))
    }

    @Test("A faithful Dataset with unknown workflow and channels cannot have them filled in yet")
    func lockOnFaithfulDataset() throws {
        let e = try P.makeEnv(); defer { P.cleanup(e) }
        let source = try P.ingest(e, workflow: nil, channels: nil)
        #expect(!(try e.service.isScientificContextLocked(sourceID: source, rootURL: e.root)))
        let id = try #require(try P.standardize(e, source).datasetIDs.first)
        #expect(try e.service.isScientificContextLocked(sourceID: source, rootURL: e.root))
        try expectLocked(e, source: source, dataset: id, changes: [
            SourceContextAmendment(workflowID: "XY"),
            SourceContextAmendment(effectiveChannels: [EffectiveChannel(id: "ch3")]),
            SourceContextAmendment(conditions: ["temperature": "10K"])
        ])
    }

    @Test("A mapped Dataset cannot have channels or conditions filled in, nor be revised in place")
    func lockOnMappedDataset() throws {
        let e = try P.makeEnv(profiles: [P.lvmProfile()]); defer { P.cleanup(e) }
        let source = try P.ingest(e, name: "dev_RT.lvm", bytes: P.lvm(), channels: nil)
        let id = try #require(try P.standardize(e, source, name: "dev_RT.lvm").datasetIDs.first)
        try expectLocked(e, source: source, dataset: id, changes: [
            SourceContextAmendment(effectiveChannels: [EffectiveChannel(id: "ch1")]),
            SourceContextAmendment(conditions: ["temperature": "10K"])
        ])
        guard case let .standardized(dataset) = try P.resolve(e, id).table else { Issue.record("not v2"); return }
        #expect(throws: LibraryAssetError.contextCorrectionRequiresDatasetRevision(source)) {
            try e.service.reviseDataset(datasetID: id, expectedRevision: 1, content: try MeasurementTableCodec.encode(mapped: dataset), operationID: "rev", rootURL: e.root)
        }
        #expect(try P.resolve(e, id).identity.revision == 1)
    }

    @Test("Deleting a mapped Source removes everything, also across a crash, and ownership is still enforced")
    func deletion() throws {
        let e = try P.makeEnv(profiles: mapped); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        let id = try #require(try P.standardize(e, source).datasetIDs.first)
        #expect(throws: LibraryAssetError.self) { try e.service.resolveMeasurementInput(datasetID: id, expectedSampleUID: e.s.uidB, rootURL: e.root) }
        let plan = try e.service.planAssetDeletion(target: .source(source), rootURL: e.root)
        e.service.faultHook = { if $0 == .deleteAfterPendingCommit { throw P.T.Crash() } }
        #expect(throws: P.T.Crash.self) { try e.service.commitAssetDeletion(target: .source(source), plan: plan, operationID: "del", rootURL: e.root) }
        e.service.faultHook = nil
        _ = try e.service.recoverPendingOperations(rootURL: e.root)
        for table in ["assets", "standardization_outcome", "source_context", "asset_dependencies"] {
            #expect(try P.count(e, "SELECT 1 AS x FROM \(table);") == 0, "\(table)")
        }
    }
}
