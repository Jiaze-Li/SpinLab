import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Task 11 P2a-2 AC1–AC5: formal correction of a table Dataset, replay and recovery, dependents,
/// retries of older tasks, reuse of a stored file, and the isolated-launch-only enablement.
/// Every Library and Mapping Book here is synthetic and temporary.
@Suite("P2a-2 scientific correction")
struct P2a2CorrectionTests {
    typealias P = P2a

    private var both: [String] { [P.ppmsProfile()] }

    /// A mapped DAT Dataset of Sample A on `ch2`.
    private func mapped(_ e: P.Env) throws -> (source: String, dataset: String) {
        let source = try P.ingest(e)
        return (source, try #require(try P.standardize(e, source).datasetIDs.first))
    }

    private func request(
        _ e: P.Env, _ source: String, profile: String = "rt_ppms", workflow: String? = nil, conditions: [String: String] = [:],
        channels: [String]? = nil, confirm: Bool = false
    ) throws -> DatasetCorrectionRequest {
        let state = try e.service.datasetCorrectionState(sourceID: source, rootURL: e.root)
        let hash = try #require(state.profiles.first { $0.id == profile }?.contentHash)
        return DatasetCorrectionRequest(
            sourceID: source, datasetID: state.datasetID, sampleUID: state.sampleUID, expectedRevision: state.revision,
            expectedContextDigest: state.contextDigest, workflowID: workflow, conditions: conditions,
            effectiveChannels: channels?.map { EffectiveChannel(id: $0) }, profileID: profile, profileHash: hash,
            confirmsSignalSourceChange: confirm
        )
    }

    @discardableResult
    private func correct(
        _ e: P.Env, _ request: DatasetCorrectionRequest, op: String = UUID().uuidString, name: String = "run_RT.dat",
        service: LibraryAssetService? = nil
    ) throws -> DatasetCorrectionReceipt {
        let adapter = try #require(P.adapter(for: name) as? any MeasurementTableLoadingAdapter)
        return try (service ?? e.service).correctSourceAndReviseDataset(request, adapter: adapter, operationID: op, rootURL: e.root)
    }

    private func restarted(_ e: P.Env) -> LibraryAssetService {
        let service = LibraryAssetService(libraryStore: e.s.store)
        service.mappingConfiguration = e.service.mappingConfiguration
        return service
    }

    /// Everything a refused or rolled-back correction must leave alone: rows, committed operations and files.
    private func fingerprint(_ e: P.Env) throws -> [String] {
        let db = try #require(try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false))
        var lines: [String] = []
        for sql in [
            "SELECT * FROM assets ORDER BY asset_id;", "SELECT * FROM sample_asset_links ORDER BY asset_id;",
            "SELECT * FROM source_context ORDER BY source_id;", "SELECT * FROM standardization_outcome ORDER BY source_id;",
            "SELECT * FROM context_amendment ORDER BY id;",
            "SELECT * FROM asset_dependencies ORDER BY consumer_asset_id, upstream_asset_id;",
            "SELECT operation_id, op_type, state FROM asset_operations WHERE state = 'committed' ORDER BY operation_id;"
        ] {
            lines += try db.query(sql).map { row in row.values.keys.sorted().map { "\($0)=\(row.values[$0]!)" }.joined(separator: "|") }
        }
        let storage = e.root.appending(path: "storage")
        let walker = try #require(FileManager.default.enumerator(atPath: storage.path))
        for case let path as String in walker {
            var isDirectory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: storage.appending(path: path).path, isDirectory: &isDirectory)
            if !isDirectory.boolValue { lines.append(path + " " + AssetHashing.sha256Hex(try Data(contentsOf: storage.appending(path: path)))) }
        }
        return lines.sorted()
    }

    private func refusal(_ code: String, _ body: () throws -> Void) {
        do { try body(); Issue.record("expected refusal \(code)") } catch let LibraryAssetError.correctionRefused(found, detail) {
            #expect(found == code, "\(detail)")
        } catch { Issue.record("expected refusal \(code), got \(error)") }
    }

    private func resistance(_ e: P.Env, _ dataset: String) throws -> [String: [Double]] {
        try P.longitudinalResistance(try P.resolve(e, dataset))
    }

    private func text(_ e: P.Env, _ sql: String) throws -> String? {
        let db = try #require(try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false))
        return try db.query(sql).first?.string("value")
    }

    // MARK: AC1 / AC4

    @Test("A wrong bridge is corrected in place: same IDs and Source, revision 2, audit, outcome, stale Live Plot only")
    func channelCorrection() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let (source, dataset) = try mapped(e)
        let bytes = try e.service.readSource(sourceID: source, rootURL: e.root)
        let sourceRecord = try e.service.listAssets(forSampleUID: e.s.uidA, rootURL: e.root).first { $0.id == source }
        let live = try e.service.registerDerivedAsset(kind: "plot", inputAssetIDs: [dataset], rootURL: e.root)
        let snapshot = try e.service.registerDerivedAsset(kind: "snapshot", inputAssetIDs: [dataset], rootURL: e.root)
        let (_, unrelated) = try { () -> (String, String) in
            let other = try P.ingest(e, name: "other_RT.dat", bytes: P.ppms(temperature: ["3", "2", "1"]), uid: e.s.uidB)
            return (other, try #require(try P.standardize(e, other).datasetIDs.first))
        }()
        let otherLive = try e.service.registerDerivedAsset(kind: "plot", inputAssetIDs: [unrelated], rootURL: e.root)
        let drawer = e.s.store.drawerRootURL(for: e.s.sampleA, rootURL: e.root).appending(path: "sample.json")
        let sampleBefore = try Data(contentsOf: drawer)
        #expect(try resistance(e, dataset) == ["ch2": [10, 20, 30]])

        var wanted = try request(e, source, channels: ["ch3"])
        let preview = try e.service.previewDatasetCorrection(wanted, adapter: PPMSDATStandardizationAdapter(), rootURL: e.root)
        #expect(preview.requiresSignalSourceConfirmation)
        let untouched = try fingerprint(e)
        refusal("signal_source_unconfirmed") { try correct(e, wanted) }
        #expect(try fingerprint(e) == untouched)

        wanted.confirmsSignalSourceChange = true
        let receipt = try correct(e, wanted, op: "fix-1")
        #expect(receipt.datasetID == dataset && receipt.revision == 2 && receipt.staleLiveAssetIDs == [live])

        let reopened = restarted(e)
        let resolved = try reopened.resolveMeasurementInput(datasetID: dataset, rootURL: e.root)
        #expect(resolved.identity.revision == 2 && resolved.identity.sourceID == source)
        #expect(try P.longitudinalResistance(resolved) == ["ch3": [100, 200, 300]])
        #expect(try reopened.readSource(sourceID: source, rootURL: e.root).bytes == bytes.bytes)
        #expect(try reopened.listAssets(forSampleUID: e.s.uidA, rootURL: e.root).first { $0.id == source } == sourceRecord)
        #expect(try reopened.effectiveChannels(sourceID: source, rootURL: e.root)?.map(\.id) == ["ch3"])
        #expect(try reopened.listMeasurementCatalog(query: .init(effectiveChannelID: "ch2"), rootURL: e.root).datasets.map(\.sampleUID) == [e.s.uidB])
        #expect(throws: LibraryAssetError.self) { try reopened.resolveMeasurementInput(datasetID: dataset, expectedRevision: 1, rootURL: e.root) }
        guard case let .standardized(table) = resolved.table else { Issue.record("not v2"); return }
        #expect(table.effectiveContext.effectiveChannels?.map(\.id) == ["ch3"])
        #expect(try text(e, "SELECT context_digest AS value FROM standardization_outcome WHERE source_id = '\(source)';") == table.mappingProvenance.contextDigest)
        #expect(try text(e, "SELECT live_state AS value FROM assets WHERE asset_id = '\(live)';") == "stale")
        #expect(try text(e, "SELECT live_state AS value FROM assets WHERE asset_id = '\(otherLive)';") == "current")
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE asset_id = '\(snapshot)' AND status = 'ready' AND live_state IS NULL;") == 1)
        #expect(try Data(contentsOf: drawer) == sampleBefore)
        let audit = try #require(try text(e, "SELECT changes_json AS value FROM context_amendment WHERE source_id = '\(source)';"))
        #expect(audit.contains("\"dataset_correction\"") && audit.contains("Bridge 2 Resistance") && audit.contains("Bridge 3 Resistance"))
        #expect(!FileManager.default.fileExists(atPath: e.root.appending(path: "storage/\(dataset)/rev_1").path))
    }

    @Test("A changed condition and a corrected unit are re-standardized from the Source; a unit the column denies is refused")
    func unitAndCondition() throws {
        let kilo = P.lvmProfile(id: "rt_lvm_k", checkTolerance: 1e9).replacingOccurrences(
            of: "\"quantity\":\"rxx\",\"sourceUnit\":\"ohm\"", with: "\"quantity\":\"rxx\",\"sourceUnit\":\"kohm\""
        ).replacingOccurrences(of: "\"requiredWorkflowID\":\"RT\"", with: "\"requiredWorkflowID\":\"RT\",\"requiredFilenameTokens\":[]")
        let e = try P.makeEnv(profiles: [P.lvmProfile()]); defer { P.cleanup(e) }
        let source = try P.ingest(e, name: "dev_RT.lvm", bytes: P.lvm(), channels: nil)
        let dataset = try #require(try P.standardize(e, source, name: "dev_RT.lvm").datasetIDs.first)
        let before = try P.resolve(e, dataset).requireUniqueColumn(.init(quantity: .rxx, channelID: "file")).values
        // Both profiles apply now; the correction names the one it means.
        try P.write(e, profiles: [P.lvmProfile(), kilo])
        let wanted = try request(e, source, profile: "rt_lvm_k", conditions: ["temperature": "10K"])
        let preview = try e.service.previewDatasetCorrection(wanted, adapter: ZurichLVMStandardizationAdapter(), rootURL: e.root)
        #expect(preview.columnChanges.count == 1)
        let change = try #require(preview.columnChanges.first)
        #expect(change.contains("Column 10 “R_H”") && change.contains("file unit ohm,") && change.contains("file unit kohm,"))
        #expect(preview.before.mappingIdentity.hasPrefix("rt_lvm, version 1, content "))
        #expect(preview.after.mappingIdentity.hasPrefix("rt_lvm_k, version 1, content "))
        let receipt = try correct(e, wanted, name: "dev_RT.lvm")
        #expect(receipt.revision == 2 && receipt.changedFields == ["condition:temperature", "mapping"])
        let resolved = try restarted(e).resolveMeasurementInput(datasetID: dataset, rootURL: e.root)
        #expect(try resolved.requireUniqueColumn(.init(quantity: .rxx, channelID: "file")).values == before.map { $0 * 1000 })
        #expect(resolved.conditions["temperature"] == "10K")
        #expect(try e.service.sourceContext(sourceID: source, rootURL: e.root)?.conditions["temperature"]?.origin == .manual)
        #expect(try e.service.listMeasurementCatalog(query: .init(conditions: ["temperature": "10K"]), rootURL: e.root).datasets.map(\.datasetID) == [dataset])

        let dat = try P.makeEnv(profiles: both); defer { P.cleanup(dat) }
        let (datSource, _) = try mapped(dat)
        try P.write(dat, profiles: [P.ppmsProfile(version: 2, columns: [P.temperatureColumn, P.fieldColumn, P.bridgeColumn(unit: "kohm")])])
        let untouched = try fingerprint(dat)
        refusal("unit_mismatch") { try correct(dat, try request(dat, datSource)) }
        #expect(try fingerprint(dat) == untouched)
    }

    @Test("A development v1 Dataset upgrades only with confirmed facts and an enabled profile; a guess is not a fact")
    func versionOneUpgrade() throws {
        let e = try P.makeEnv(profiles: both, enabled: []); defer { P.cleanup(e) }
        let source = try P.ingest(e, origin: .fallback, channels: nil)
        let dataset = try #require(try P.standardize(e, source).datasetIDs.first)
        #expect(try e.service.datasetCorrectionState(sourceID: source, rootURL: e.root).unavailableReason != nil)
        let book = e.service.mappingConfiguration
        e.service.mappingConfiguration = MeasurementMappingConfiguration(enabledWorkflows: ["RT"], loadBook: book.loadBook, filenameRules: book.filenameRules)
        let untouched = try fingerprint(e)
        // The stored workflow is only a guess, and no channel is confirmed.
        refusal("mapping_not_enabled") { try correct(e, try request(e, source, channels: ["ch2"])) }
        refusal("channel_unconfirmed") { try correct(e, try request(e, source, workflow: "RT")) }
        #expect(try fingerprint(e) == untouched)
        let receipt = try correct(e, try request(e, source, workflow: "RT", channels: ["ch2"]))
        #expect(receipt.datasetID == dataset && receipt.revision == 2)
        #expect(try resistance(e, dataset) == ["ch2": [10, 20, 30]])
        #expect(try e.service.sourceContext(sourceID: source, rootURL: e.root)?.workflowOrigin == .manual)
    }

    // MARK: AC2

    @Test("Every refusal leaves context, Dataset, outcome, dependents, audit and files exactly as they were")
    func refusals() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let (source, dataset) = try mapped(e)
        _ = try e.service.registerDerivedAsset(kind: "plot", inputAssetIDs: [dataset], rootURL: e.root)
        let good = try request(e, source, channels: ["ch3"], confirm: true)
        let untouched = try fingerprint(e)

        refusal("nothing_to_correct") { try correct(e, try request(e, source)) }
        refusal("signal_group_count") { try correct(e, try request(e, source, channels: ["ch2", "ch3"], confirm: true)) }
        refusal("missing_required_signal") { try correct(e, try request(e, source, channels: ["ch7"], confirm: true)) }
        refusal("mapping_not_enabled") { try correct(e, try request(e, source, workflow: "XY", confirm: true)) }
        var stale = good; stale.expectedRevision = 7
        #expect(throws: LibraryAssetError.staleRevision(datasetID: dataset, expected: 7, current: 1)) { try correct(e, stale) }
        var moved = good; moved.expectedContextDigest = "other"
        refusal("context_changed") { try correct(e, moved) }
        var foreign = good; foreign.sampleUID = e.s.uidB
        #expect(throws: LibraryAssetError.self) { try correct(e, foreign) }
        try P.writeBook(e, "{")
        refusal("mapping_book_corrupt") { try correct(e, good) }
        try P.removeBook(e)
        refusal("mapping_book_unavailable") { try correct(e, good) }
        try P.write(e, profiles: [P.ppmsProfile(version: 2)])
        refusal("mapping_changed") { try correct(e, good) }
        try P.write(e, profiles: both)
        // The older routes cannot do it either.
        #expect(throws: LibraryAssetError.contextCorrectionRequiresDatasetRevision(source)) {
            try e.service.amendSourceContext(sourceID: source, operationID: "bypass", changes: SourceContextAmendment(conditions: ["temperature": "1K"]), rootURL: e.root)
        }
        guard case let .standardized(table) = try P.resolve(e, dataset).table else { Issue.record("not v2"); return }
        #expect(throws: LibraryAssetError.contextCorrectionRequiresDatasetRevision(source)) {
            try e.service.reviseDataset(datasetID: dataset, expectedRevision: 1, content: try MeasurementTableCodec.encode(mapped: table), operationID: "rev", rootURL: e.root)
        }
        #expect(try P.standardize(e, source).datasetIDs == [dataset])
        let afterRoutes = try fingerprint(e)
        // Only the idempotent re-standardization added its own receipt.
        #expect(Set(afterRoutes).subtracting(untouched).allSatisfy { $0.contains("op_type=") })

        let payload = e.root.appending(path: "storage/\(source)/payload.bin")
        let bytes = try Data(contentsOf: payload)
        try FileManager.default.removeItem(at: payload)
        #expect(throws: LibraryAssetError.self) { try correct(e, good) }
        try bytes.write(to: payload)

        _ = try e.s.store.moveSampleToTrash(sample: e.s.sampleA, rootURL: e.root)
        #expect(throws: LibraryAssetError.self) { try correct(e, good) }
        #expect(try fingerprint(e) == afterRoutes)
    }

    @Test("Signals another Sample holds, or may hold, in the same file are never taken over")
    func otherSampleSignals() throws {
        for theirs in [["ch1"], nil] as [[String]?] {
            let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
            let (source, _) = try mapped(e)
            _ = try P.ingest(e, uid: e.s.uidB, channels: theirs)
            let untouched = try fingerprint(e)
            refusal(theirs == nil ? "ownership_unclear" : "signals_of_another_sample") {
                try correct(e, try request(e, source, channels: ["ch1"], confirm: true))
            }
            #expect(try fingerprint(e) == untouched)
            if theirs != nil { #expect(try correct(e, try request(e, source, channels: ["ch3"], confirm: true)).revision == 2) }
        }
    }

    @Test("A non-table Dataset and a read-only instance cannot be corrected")
    func notApplicableAndReadOnly() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let afm = try P.T.ingest(e.s)
        #expect(try e.service.datasetCorrectionState(sourceID: afm.sourceID, rootURL: e.root).unavailableReason?.contains("table") == true)
        let (source, _) = try mapped(e)
        let wanted = try request(e, source, channels: ["ch3"], confirm: true)
        let untouched = try fingerprint(e)
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "p2a2lease_\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: lockDir) }
        let other = LibraryWriteLease(lockDirectory: lockDir)
        let mine = LibraryWriteLease(lockDirectory: lockDir)
        #expect(other.acquire(rootURL: e.root) == .writable)
        defer { other.release(); mine.release() }
        try LibraryWriteLease.$testScoped.withValue(mine) {
            guard case .readOnly = mine.acquire(rootURL: e.root) else { Issue.record("expected read-only"); return }
            #expect {
                try correct(e, wanted)
            } throws: { error in
                guard case .state = (error as? AppError) else { return false }
                return true
            }
        }
        #expect(try fingerprint(e) == untouched)
    }

    // MARK: AC3

    @Test("An operation ID is bound to its request; the receipt replays after later corrections and without the book")
    func replay() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let (source, dataset) = try mapped(e)
        let first = try request(e, source, channels: ["ch3"], confirm: true)
        let receipt = try correct(e, first, op: "x")
        #expect(try correct(e, first, op: "x") == receipt)
        for change in [
            { (r: inout DatasetCorrectionRequest) in r.expectedRevision = 2 }, { $0.profileHash = "different" },
            { $0.conditions = ["temperature": "2K"] }, { $0.datasetID = "dst_other" }, { $0.sourceID = "src_other" }
        ] {
            var other = first; change(&other)
            #expect(throws: LibraryAssetError.operationRequestMismatch("x")) { try correct(e, other, op: "x") }
        }
        // A late request built before the first correction is stale.
        #expect(throws: LibraryAssetError.staleRevision(datasetID: dataset, expected: 1, current: 2)) { try correct(e, first, op: "late") }
        #expect(try correct(e, try request(e, source, channels: ["ch1"], confirm: true), op: "y").revision == 3)
        try P.removeBook(e)
        let historical = try correct(e, first, op: "x", service: restarted(e))
        #expect(historical.revision == 2 && historical.currentRevision == 3 && historical.isSuperseded)
        #expect(try resistance(e, dataset) == ["ch1": [1, 2, 3]])
    }

    @Test("A crash at any boundary leaves wholly the old or wholly the new state, and the retry uses the bound profile",
          arguments: [AssetFaultPoint.reviseAfterStaging, .reviseAfterPublish, .correctionBeforeCommit, .correctionDuringCommit, .reviseAfterCommit])
    func crash(point: AssetFaultPoint) throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let (source, dataset) = try mapped(e)
        let live = try e.service.registerDerivedAsset(kind: "plot", inputAssetIDs: [dataset], rootURL: e.root)
        let wanted = try request(e, source, channels: ["ch3"], confirm: true)
        let original = try fingerprint(e)
        e.service.faultHook = { if $0 == point { throw P.T.Crash() } }
        #expect(throws: P.T.Crash.self) { try correct(e, wanted, op: "k") }
        e.service.faultHook = nil
        let service = restarted(e)
        _ = try service.recoverPendingOperations(rootURL: e.root)
        let committed = point == .reviseAfterCommit
        if committed {
            #expect(try resistance(e, dataset) == ["ch3": [100, 200, 300]])
        } else {
            #expect(try fingerprint(e) == original)
            #expect(try resistance(e, dataset) == ["ch2": [10, 20, 30]])
        }
        // The rules change after the crash; the same operation still means what was confirmed.
        try P.write(e, profiles: [P.ppmsProfile(version: 2)])
        let receipt = try correct(e, wanted, op: "k", service: service)
        #expect(receipt.revision == 2 && receipt.staleLiveAssetIDs == [live])
        #expect(try resistance(e, dataset) == ["ch3": [100, 200, 300]])
        #expect(try P.count(e, "SELECT 1 AS x FROM context_amendment;") == 1)
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == 1)
        let revisions = try FileManager.default.contentsOfDirectory(atPath: e.root.appending(path: "storage/\(dataset)").path)
        #expect(revisions.filter { $0 != ".DS_Store" } == ["rev_2"])
    }

    @Test("A corrected Dataset can still be deleted with its Source")
    func deletionAfterCorrection() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let (source, _) = try mapped(e)
        try correct(e, try request(e, source, channels: ["ch3"], confirm: true))
        let plan = try e.service.planAssetDeletion(target: .source(source), rootURL: e.root)
        _ = try e.service.commitAssetDeletion(target: .source(source), plan: plan, operationID: "del", rootURL: e.root)
        #expect(try P.count(e, "SELECT 1 AS x FROM assets;") == 0)
        #expect(try P.count(e, "SELECT 1 AS x FROM context_amendment;") == 0)
    }

    // MARK: AC5 — older tasks and reuse

    private func interrupt(_ e: P.Env, _ source: String, op: String) throws {
        e.service.faultHook = { if $0 == .standardizeBeforeCommit { throw P.T.Crash() } }
        #expect(throws: P.T.Crash.self) { try P.standardize(e, source, op: op) }
        e.service.faultHook = nil
    }

    @Test("An interrupted task finishes with the later receipt of the same intent, also after a correction, any number of times")
    func interruptedThenSucceededElsewhere() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        try interrupt(e, source, op: "inbox-std")
        let later = try P.standardize(e, source, op: "restd")
        #expect(try P.standardize(e, source, op: "inbox-std") == later)
        #expect(try P.standardize(e, source, op: "inbox-std") == later)
        try correct(e, try request(e, source, channels: ["ch3"], confirm: true))
        #expect(try P.standardize(e, source, op: "inbox-std") == later)
        #expect(try e.service.supersedingRevision(standardizeOperationID: "inbox-std", rootURL: e.root) == 2)
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == 1)
        #expect(try resistance(e, try #require(later.datasetIDs.first)) == ["ch3": [100, 200, 300]])

        // Interrupted, then answered and corrected before the old task is retried at all.
        let f = try P.makeEnv(profiles: both); defer { P.cleanup(f) }
        let second = try P.ingest(f)
        try interrupt(f, second, op: "old-std")
        let answered = try P.standardize(f, second, op: "restd")
        try correct(f, try request(f, second, channels: ["ch3"], confirm: true))
        #expect(try P.standardize(f, second, op: "old-std") == answered)
        #expect(try P.count(f, "SELECT 1 AS x FROM context_amendment;") == 1)
    }

    @Test("An interrupted task whose information differs from what succeeded is a final conflict, not a result")
    func realConflict() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        try interrupt(e, source, op: "inbox-std")
        _ = try e.service.recoverPendingOperations(rootURL: e.root)
        _ = try e.service.amendSourceContext(sourceID: source, operationID: "more", changes: SourceContextAmendment(conditions: ["temperature": "10K"]), rootURL: e.root)
        _ = try P.standardize(e, source, op: "restd")
        let untouched = try fingerprint(e)
        #expect(throws: LibraryAssetError.standardizationSuperseded(source)) { try P.standardize(e, source, op: "inbox-std") }
        #expect(try fingerprint(e) == untouched)
    }

    @Test("A task that never started is never answered with another Source's receipt")
    func foreignIngestReceipt() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        func ingest(_ name: String, _ bytes: Data, op: String) throws -> String {
            try e.service.ingestSource(SourceIngestRequest(
                sourceFileURL: try WP1SourceIngestTests.writeFile(bytes, name: name), targetSampleUID: e.s.uidA,
                operationID: op, context: SourceContextInput(workflowID: "RT", workflowOrigin: .manual),
                effectiveChannels: [EffectiveChannel(id: "ch2")]
            ), rootURL: e.root).sourceID
        }
        let own = try ingest("first_RT.dat", P.ppms(), op: "dep")
        let other = try ingest("second_RT.dat", P.ppms(temperature: ["3", "2", "1"]), op: "other-dep")
        _ = try P.standardize(e, other, op: "restd")
        let untouched = try fingerprint(e)
        #expect(throws: LibraryAssetError.operationRequestMismatch("dep-std")) { try P.standardize(e, other, op: "dep-std") }
        #expect(try fingerprint(e) == untouched)
        // The same task is still answered for the Source its ingest stored.
        let later = try P.standardize(e, own, op: "restd-own")
        #expect(try P.standardize(e, own, op: "dep-std") == later)
    }

    @Test("A replayed first ingest after a correction returns its original receipt, marked as replaced, and changes nothing")
    func ingestReplayAfterCorrection() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let file = try WP1SourceIngestTests.writeFile(P.ppms(), name: "run_RT.dat")
        func ingest() throws -> AssetIngestResult {
            try e.service.ingestAsset(
                sourceFileURL: file, adapter: PPMSDATStandardizationAdapter(), targetSampleUID: e.s.uidA, operationID: "dep",
                context: SourceContextInput(workflowID: "RT", workflowOrigin: .manual),
                effectiveChannels: [EffectiveChannel(id: "ch2")], rootURL: e.root
            )
        }
        let first = try ingest()
        #expect(first.supersededByRevision == nil)
        try correct(e, try request(e, first.sourceID, channels: ["ch3"], confirm: true))
        let untouched = try fingerprint(e)
        let replay = try ingest()
        #expect(replay.datasetIDs == first.datasetIDs && replay.datasetRevision == 1 && replay.supersededByRevision == 2)
        #expect(try fingerprint(e) == untouched)
    }

    @Test("Reusing a stored file never drops newly stated information silently; storing a separate Source stays possible")
    func reuseKeepsNothingSilently() throws {
        let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
        let file = try WP1SourceIngestTests.writeFile(P.ppms(), name: "run_RT.dat")
        func ingest(_ context: SourceContextInput, channels: [String]?, reuse: String?) throws -> SourceReceipt {
            try e.service.ingestSource(SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString, context: context,
                effectiveChannels: channels?.map { EffectiveChannel(id: $0) }, reuseSourceID: reuse
            ), rootURL: e.root)
        }
        let stored = try ingest(SourceContextInput(workflowID: "RT", workflowOrigin: .manual), channels: nil, reuse: nil)
        let condition = SourceContextInput(conditions: ["temperature": ContextConditionValue(value: "10K", origin: .manual)])
        for (context, channels) in [(condition, nil), (.unknown, ["ch2"])] as [(SourceContextInput, [String]?)] {
            #expect(throws: LibraryAssetError.self) { try ingest(context, channels: channels, reuse: stored.sourceID) }
        }
        #expect(try ingest(SourceContextInput(workflowID: "RT", workflowOrigin: .manual), channels: nil, reuse: stored.sourceID).sourceID == stored.sourceID)
        #expect(try ingest(condition, channels: ["ch2"], reuse: nil).sourceID != stored.sourceID)
    }

    @Test("Through the Inbox: an interrupted deposit finishes after a later success; a real conflict is shown as final")
    func inboxRetry() throws {
        for conflicting in [false, true] {
            let e = try P.makeEnv(profiles: both); defer { P.cleanup(e) }
            let file = try WP1SourceIngestTests.writeFile(P.ppms(), name: "run_RT.dat")
            let pending = SpinLabDomain.PendingImport(
                id: UUID(), fileName: file.lastPathComponent, sourceFilePath: file.path, originalFilePath: file.path,
                parsedHints: SpinLabDomain.ParsedFilenameHints(workflowID: "RT")
            )
            let draft = PendingImportConfirmationDraft(
                batchName: "", sampleName: "", measurementName: "", workflowID: "RT", conditionValues: [:],
                selectedExistingProjectName: PendingImportConfirmationDraft.noProjectOption, newProjectName: "",
                v2Targets: [V2IngestTarget(sampleUID: e.s.uidA, ingestOperationID: "dep", effectiveChannelIDs: ["ch2"])]
            )
            let inbox = InboxArchiveApplyService(makeAssetService: { _ in e.service })
            let index = try e.s.store.syncIndexFromFilesystem(rootURL: e.root)
            func apply() throws -> V2TargetApplyResult {
                try #require(try inbox.apply(
                    pending: pending, targets: [], libraryIndex: index, libraryStore: e.s.store, libraryRootURL: e.root, draft: draft
                ).v2TargetResults.first)
            }
            e.service.faultHook = { if $0 == .standardizeBeforeCommit { throw P.T.Crash() } }
            let first = try apply()
            e.service.faultHook = nil
            let source = try #require(first.sourceID)
            guard case .pending = first.standardize else { Issue.record("expected an interrupted step"); continue }
            _ = try e.service.recoverPendingOperations(rootURL: e.root)
            if conflicting {
                _ = try e.service.amendSourceContext(sourceID: source, operationID: "more", changes: SourceContextAmendment(conditions: ["temperature": "10K"]), rootURL: e.root)
            }
            _ = try P.standardize(e, source, op: "restd")
            for _ in 0..<2 {
                let retried = try apply()
                if conflicting {
                    guard case .conflict = retried.standardize else { Issue.record("expected a conflict"); continue }
                    #expect(!retried.isFinished && retried.problem != nil)
                } else {
                    #expect(retried.standardize == .standardized && retried.isFinished && retried.notice == nil)
                }
            }
            if !conflicting {
                try correct(e, try request(e, source, channels: ["ch3"], confirm: true))
                #expect(try apply().notice?.contains("revision 2") == true)
            }
            #expect(try P.count(e, "SELECT 1 AS x FROM assets;") == 2)
        }
    }

    // MARK: Test-only enablement

    @Test("Only an isolated test launch can enable a mapping; an ordinary launch ignores the files")
    func isolatedEnablement() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "p2a2iso_\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let config = base.appending(path: "config", directoryHint: .isDirectory)
        let directory = config.appending(path: MeasurementMappingConfiguration.syntheticDirectoryName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let isolation = IsolatedLaunch.Configuration(configDirectory: config, libraryRoot: base.appending(path: "library"))
        // Production maps RT, AHE, 3w and MR; without synthetic files an isolated launch is no different.
        #expect(MeasurementMappingConfiguration.production.enabledWorkflows == ["RT", "ahe", "3w", "MR"])
        #expect(MeasurementMappingConfiguration.resolve(isolation: isolation).enabledWorkflows == ["RT", "ahe", "3w", "MR"])
        try Data("[\"RT\",\"XY\"]".utf8).write(to: directory.appending(path: MeasurementMappingConfiguration.syntheticEnablementFileName))
        try Data("{\"schemaVersion\":1,\"profiles\":[\(P.ppmsProfile())]}".utf8).write(to: directory.appending(path: MeasurementMappingBook.fileName))
        let enabled = MeasurementMappingConfiguration.resolve(isolation: isolation)
        #expect(enabled.enabledWorkflows == ["RT", "XY"] && enabled.loadBook().book?.profiles.map(\.id) == ["rt_ppms"])
        #expect(MeasurementMappingConfiguration.resolve(isolation: nil).enabledWorkflows == ["RT", "ahe", "3w", "MR"])
        #expect(IsolatedLaunch.active == nil && LibraryAssetService().mappingConfiguration.enabledWorkflows == ["RT", "ahe", "3w", "MR"])
    }
}
