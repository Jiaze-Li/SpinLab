// Test-only entry points over the shared asset store: single lookups, a file-less derived asset, and a
// content-only Dataset revision. The app reads assets through the catalog, status and sample queries, and
// revises a Dataset only through the scientific correction
// (unused-code rule 6a: code only tests call is not product code).
import Foundation
@testable import SpinLabApp
@testable import SpinLabCore

extension LibraryAssetService {
    func sourceOwnership(sourceID: String, rootURL: URL) throws -> SourceOwnershipRecord? {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            return nil
        }
        return try sourceOwnership(db, sourceID: sourceID)
    }

    /// The read-only contract other steps use to get a stored Source: verified bytes or an error.
    func readSource(sourceID: String, rootURL: URL) throws -> SourceContent {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            throw LibraryAssetError.assetNotFound(sourceID)
        }
        return try readSource(db, sourceID: sourceID, rootURL: rootURL)
    }

    /// Derives the active sample UID(s) associated with an asset through the ownership/dependency chain:
    /// Source → active owner, Dataset → Source → active owner, Plot/Snapshot → input Datasets → active owners.
    func derivedSampleUIDs(forAssetID assetID: String, rootURL: URL) throws -> [String] {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager),
              let record = try assetRecord(db, id: assetID) else {
            return []
        }
        switch record.kind {
        case "source":
            if let owner = try sourceOwnership(db, sourceID: assetID), !owner.isHistorical {
                return [owner.sampleUID]
            }
            return []
        case "dataset":
            let rows = try db.query(
                """
                SELECT l.sample_uid FROM asset_dependencies d
                JOIN sample_asset_links l ON l.asset_id = d.upstream_asset_id
                WHERE d.consumer_asset_id = ? AND d.dependency_kind = 'dataset_source' AND l.ownership_status = 'active';
                """,
                [.text(assetID)]
            )
            return rows.compactMap { $0.string("sample_uid") }.sorted()
        default:
            let rows = try db.query(
                """
                SELECT DISTINCT l.sample_uid FROM asset_dependencies d_plot
                JOIN asset_dependencies d_src ON d_src.consumer_asset_id = d_plot.upstream_asset_id AND d_src.dependency_kind = 'dataset_source'
                JOIN sample_asset_links l ON l.asset_id = d_src.upstream_asset_id
                WHERE d_plot.consumer_asset_id = ? AND d_plot.dependency_kind IN ('live_input', 'snapshot_input')
                  AND l.ownership_status = 'active'
                ORDER BY l.sample_uid;
                """,
                [.text(assetID)]
            )
            return rows.compactMap { $0.string("sample_uid") }
        }
    }

    /// Registers a file-less derived asset (`plot` / `snapshot`) with its dataset inputs.
    /// Sample associations are derived from `Dataset -> Source -> Sample` (K5), never persisted directly.
    @discardableResult
    func registerDerivedAsset(
        kind: String, inputAssetIDs: [String], rootURL: URL
    ) throws -> String {
        guard kind == "plot" || kind == "snapshot" else { throw LibraryAssetError.invalidPayload("unsupported derived kind '\(kind)'") }
        guard !inputAssetIDs.isEmpty else { throw LibraryAssetError.invalidPayload("derived asset requires at least one input") }
        try requireV2(rootURL)
        try requireWritable(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager) else {
            throw LibraryAssetError.assetNotFound(inputAssetIDs.first ?? "")
        }
        _ = try recoverPending(db: db, rootURL: rootURL)
        let prefix = kind == "plot" ? "plt_" : "snp_"
        let id = prefix + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let dependencyKind = kind == "plot" ? "live_input" : "snapshot_input"
        try db.transaction {
            let now = Self.timestamp()
            try insertAsset(
                db, id: id, kind: kind, format: "relation_only_v1", status: "ready", relPath: "storage/\(id)",
                revision: 1, sha256: nil, byteSize: nil, originalFilename: nil,
                liveState: kind == "plot" ? "current" : nil, files: [], now: now
            )
            var hasActiveSample = false
            for input in Set(inputAssetIDs).sorted() {
                guard let record = try assetRecord(db, id: input), record.status == "ready" else {
                    throw LibraryAssetError.assetNotFound(input)
                }
                guard record.kind == "dataset" else {
                    throw LibraryAssetError.ownershipViolation("derived asset '\(kind)' input '\(input)' must be a dataset, not '\(record.kind)'")
                }
                let activeOwners = try db.query(
                    """
                    SELECT 1 FROM asset_dependencies d
                    JOIN sample_asset_links l ON l.asset_id = d.upstream_asset_id
                    WHERE d.consumer_asset_id = ? AND d.dependency_kind = 'dataset_source' AND l.ownership_status = 'active'
                    LIMIT 1;
                    """,
                    [.text(input)]
                )
                if !activeOwners.isEmpty { hasActiveSample = true }
                try db.execute(
                    "INSERT INTO asset_dependencies(consumer_asset_id, upstream_asset_id, dependency_kind, signal_locator) VALUES (?, ?, ?, NULL);",
                    [.text(id), .text(input), .text(dependencyKind)]
                )
            }
            guard hasActiveSample else {
                throw LibraryAssetError.ownershipViolation("derived asset '\(kind)' requires at least one dataset with an active sample owner")
            }
        }
        return id
    }

    /// Number of audit rows for a Source (test and UI support).
    func contextAmendmentCount(sourceID: String, rootURL: URL) throws -> Int {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            return 0
        }
        return Int(try db.query("SELECT COUNT(*) AS n FROM context_amendment WHERE source_id = ?;", [.text(sourceID)]).first?.int("n") ?? 0)
    }

    func followupStates(sourceID: String, rootURL: URL) throws -> [String: String] {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            return [:]
        }
        var result: [String: String] = [:]
        for row in try db.query("SELECT standardize_operation_id, state FROM coordinator_followup WHERE source_id = ?;", [.text(sourceID)]) {
            if let id = row.string("standardize_operation_id"), let state = row.string("state") { result[id] = state }
        }
        return result
    }

    /// Replaces the content of an existing Dataset with a corrected one, keeping its ID.
    ///
    /// `expectedRevision` is the revision the caller read when the correction started. The commit
    /// is rejected when the Dataset moved on in the meantime (late writer, A→B→A included).
    /// Dependent Live assets become stale; Snapshots and confirmed Sample Results are untouched.
    func reviseDataset(
        datasetID: String,
        expectedRevision: Int,
        content: StandardizedDatasetContent,
        operationID: String,
        rootURL: URL
    ) throws -> AssetReviseResult {
        try requireV2(rootURL)
        try requireWritable(rootURL)
        try validateFileNames(content.files)
        try validateOperationID(operationID)

        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }

        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager) else {
            throw LibraryAssetError.assetNotFound(datasetID)
        }
        _ = try recoverPending(db: db, rootURL: rootURL)

        if let existing = try operation(db, id: operationID) {
            guard existing.type == "revise" else { throw LibraryAssetError.operationKindMismatch(operationID) }
            if existing.state == "committed", let result = try decodeJSON(ReviseOpPayload.self, existing.payload).result {
                return result
            }
        }

        let entries = content.files.map(AssetFileEntry.make)
        var payload: ReviseOpPayload!

        // Transaction 1: validate the starting revision and persist the recovery intent before any file work.
        try db.transaction {
            try db.execute("DELETE FROM asset_operations WHERE operation_id = ? AND state = 'aborted';", [.text(operationID)])
            guard let record = try assetRecord(db, id: datasetID), record.kind == "dataset" else {
                throw LibraryAssetError.assetNotFound(datasetID)
            }
            guard record.status == "ready" else { throw LibraryAssetError.assetNotReady(datasetID) }
            guard record.format == content.format else {
                throw LibraryAssetError.invalidPayload("format '\(content.format)' does not match dataset format '\(record.format)'")
            }
            guard record.currentRevision == expectedRevision else {
                throw LibraryAssetError.staleRevision(datasetID: datasetID, expected: expectedRevision, current: record.currentRevision)
            }
            // A mapped Dataset (or turning a Dataset into one) changes scientific meaning, which this
            // content-only transaction cannot keep consistent with the Source context and outcome.
            if record.format == MeasurementTableCodec.format {
                let sourceID = try db.query(
                    "SELECT upstream_asset_id FROM asset_dependencies WHERE consumer_asset_id = ? AND dependency_kind = 'dataset_source';",
                    [.text(datasetID)]
                ).first?.string("upstream_asset_id") ?? datasetID
                let mapped = try db.query(
                    "SELECT 1 AS present FROM standardization_outcome WHERE source_id = ? AND mapping_hash IS NOT NULL;", [.text(sourceID)]
                )
                let incoming = Dictionary(content.files.map { ($0.name, $0.data) }, uniquingKeysWith: { first, _ in first })
                if !mapped.isEmpty || (try? MeasurementTableCodec.storedVersion(files: incoming)) == MeasurementTableCodec.mappedCodecVersion {
                    throw LibraryAssetError.contextCorrectionRequiresDatasetRevision(sourceID)
                }
            }
            let next = expectedRevision + 1
            payload = ReviseOpPayload(
                datasetID: datasetID, expectedRevision: expectedRevision, nextRevision: next,
                stagingRelPath: "storage/\(datasetID)/.staging_\(operationID)",
                targetRelPath: "storage/\(datasetID)/rev_\(next)",
                oldRelPath: record.storageRelPath, files: entries, oldFiles: record.files,
                cleanupPending: false, result: nil
            )
            try insertOperation(db, id: operationID, type: "revise", state: "pending", payload: try encodeJSON(payload))
        }

        try stageAndPublishRevision(db: db, operationID: operationID, payload: payload, files: content.files, rootURL: rootURL) {
            try abortRevise(db: db, operationID: operationID, payload: payload, rootURL: rootURL)
        }

        // Transaction 2: final commit.
        try db.transaction {
            let stale = try commitRevisionRows(db, payload: payload)
            payload.result = AssetReviseResult(datasetID: datasetID, revision: payload.nextRevision, staleLiveAssetIDs: stale)
            payload.cleanupPending = true
            try updateOperation(db, id: operationID, state: "committed", payload: try encodeJSON(payload))
        }
        try fault(.reviseAfterCommit)
        try finishRevisionCleanup(db: db, operationID: operationID, payload: payload, rootURL: rootURL)
        return payload.result!
    }
}

extension PlotAssetRow {
    /// A Plot row that lost its inputs, or an input that lost its channel.
    var isCorrupt: Bool { inputs.isEmpty || inputs.contains { $0.channelID == nil } }
}

extension LibraryAssetDatabase {
    /// Opens (creating) a bare connection without schema validation, to build historical-schema
    /// fixtures and to inject faults.
    static func openForTesting(at url: URL) throws -> LibraryAssetDatabase {
        try LibraryAssetDatabase(url: url, create: true, useWAL: false)
    }
}

extension LibraryStore {
    /// A pre-existing unmarked Library for tests of the old paths.
    func initializeLegacyFixture(at root: URL) throws {
        try fileManager.createDirectory(at: root.appending(path: "batches"), withIntermediateDirectories: true)
        try ensureRootDirectories(at: root)
    }

    /// Explicitly initializes a Storage v2 library root (for isolated test libraries).
    /// Refuses if the root is already V1 or in an invalid/mixed state.
    func initializeV2Library(at rootURL: URL) throws {
        try LibraryWriteLease.shared.ensureWritable(rootURL)
        switch resolveLayout(at: rootURL) {
        case .uninitialized, .v2:
            break
        case .v1:
            throw LibraryLayoutError.mixedLayouts("Cannot initialize Storage v2 in an existing V1 library.")
        case let .invalid(layoutError):
            throw layoutError
        }
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try ensureRootDirectories(at: rootURL)
    }
}

extension LibraryAssetService {
    /// Sequential ingest then standardize. Standardization problems never undo the stored Source:
    /// a refusal is reported through an empty `datasetIDs`; a technical error is thrown after the
    /// Source is already safe, and a retry only repeats the standardize step.
    func ingestAsset(
        sourceFileURL: URL,
        adapter: (any AssetStandardizationAdapter)?,
        targetSampleUID: String,
        operationID: String,
        reuseSourceID: String? = nil,
        context: SourceContextInput? = nil,
        effectiveChannels: [EffectiveChannel]? = nil,
        autoPlotIntent: AutoPlotIntent? = nil,
        rootURL: URL
    ) throws -> AssetIngestResult {
        let receipt = try ingestSource(
            SourceIngestRequest(
                sourceFileURL: sourceFileURL, targetSampleUID: targetSampleUID, operationID: operationID,
                context: context ?? SourceContextInput(legacyPath: sourceFileURL.path),
                effectiveChannels: effectiveChannels, reuseSourceID: reuseSourceID
            ),
            rootURL: rootURL
        )
        let standardizeOp = Self.standardizeOperationID(forIngest: operationID)
        // A replay keeps the intent persisted by the first attempt and ignores a newly supplied one.
        if let autoPlotIntent, try !operationExists(standardizeOp, rootURL: rootURL) {
            try recordFollowup(
                standardizeOperationID: standardizeOp, sourceID: receipt.sourceID,
                kind: Self.autoPlotFollowupKind, requestJSON: encodeJSON(autoPlotIntent), rootURL: rootURL
            )
        }
        let storedIntent = try followupIntent(standardizeOperationID: standardizeOp, rootURL: rootURL)
        let result = try standardizeSource(
            sourceID: receipt.sourceID, adapter: adapter, operationID: standardizeOp, rootURL: rootURL
        )
        switch result {
        case let .standardized(datasetIDs, revision):
            return AssetIngestResult(
                sourceID: receipt.sourceID, datasetIDs: datasetIDs, sampleUID: receipt.sampleUID,
                datasetRevision: revision, reusedSource: receipt.reusedSource, autoPlotIntent: storedIntent,
                supersededByRevision: try supersedingRevision(standardizeOperationID: standardizeOp, rootURL: rootURL)
            )
        case .notStandardized:
            return AssetIngestResult(
                sourceID: receipt.sourceID, datasetIDs: [], sampleUID: receipt.sampleUID,
                datasetRevision: 1, reusedSource: receipt.reusedSource, autoPlotIntent: nil
            )
        }
    }
}
