import Foundation

// MARK: - Dataset correction (same dataset ID, monotonically increasing revision)

extension LibraryAssetService {
    struct ReviseOpPayload: Codable {
        var datasetID: String
        var expectedRevision: Int
        var nextRevision: Int
        var stagingRelPath: String
        var targetRelPath: String
        var oldRelPath: String
        var files: [AssetFileEntry]
        var oldFiles: [AssetFileEntry]
        var cleanupPending: Bool
        var result: AssetReviseResult?
    }

    // MARK: Revision steps of the scientific correction (Task 11 P2a-2) and of recovery

    /// Writes the next revision into the operation's own staging directory and renames it into place.
    /// The current revision stays valid until the caller commits.
    func stageAndPublishRevision(
        db: LibraryAssetDatabase, operationID: String, payload: ReviseOpPayload, files: [StandardizedFile], rootURL: URL,
        abort: () throws -> Void
    ) throws {
        // Independent staging directory; the formal revision directories are untouched here.
        try writeFiles(files, toRelativeDirectory: payload.stagingRelPath, rootURL: rootURL)
        try verifyFiles(payload.files, relativeDirectory: payload.stagingRelPath, rootURL: rootURL)
        try fault(.reviseAfterStaging)

        // Publish inside the serial critical section: re-check, then atomic rename.
        let current = try currentRevision(db, datasetID: payload.datasetID)
        guard current == payload.expectedRevision else {
            try abort()
            throw LibraryAssetError.staleRevision(datasetID: payload.datasetID, expected: payload.expectedRevision, current: current ?? -1)
        }
        let stagingURL = try storageURL(rootURL: rootURL, relativePath: payload.stagingRelPath)
        let targetURL = try storageURL(rootURL: rootURL, relativePath: payload.targetRelPath)
        guard !fileManager.fileExists(atPath: targetURL.path) else {
            throw LibraryAssetError.cleanupFailed("revision directory '\(payload.targetRelPath)' already exists")
        }
        try fileManager.moveItem(at: stagingURL, to: targetURL)
        try syncDirectory(targetURL.deletingLastPathComponent())
        try fault(.reviseAfterPublish)
    }

    /// The Dataset row and dependent Live states of a new revision. Call inside the commit transaction.
    /// - Returns: the Live assets that became stale.
    func commitRevisionRows(_ db: LibraryAssetDatabase, payload: ReviseOpPayload) throws -> [String] {
        let datasetID = payload.datasetID
        guard try currentRevision(db, datasetID: datasetID) == payload.expectedRevision else {
            throw LibraryAssetError.staleRevision(datasetID: datasetID, expected: payload.expectedRevision, current: -1)
        }
        let now = Self.timestamp()
        let byteSize = payload.files.reduce(Int64(0)) { $0 + Int64($1.size) }
        try db.execute(
            """
            UPDATE assets SET current_revision = ?, storage_rel_path = ?, sha256 = ?, byte_size = ?, files_json = ?, updated_at = ?
            WHERE asset_id = ?;
            """,
            [
                .int(Int64(payload.nextRevision)), .text(payload.targetRelPath), .text(AssetHashing.digest(of: payload.files)),
                .int(byteSize), .text(try AssetFileEntry.encodeList(payload.files)), .text(now), .text(datasetID)
            ]
        )
        let stale = try db.query(
            """
            SELECT d.consumer_asset_id AS id FROM asset_dependencies d JOIN assets a ON a.asset_id = d.consumer_asset_id
            WHERE d.upstream_asset_id = ? AND d.dependency_kind = 'live_input' AND a.live_state IS NOT NULL;
            """,
            [.text(datasetID)]
        ).compactMap { $0.string("id") }
        for id in stale {
            try db.execute("UPDATE assets SET live_state = 'stale', updated_at = ? WHERE asset_id = ?;", [.text(now), .text(id)])
        }
        return stale.sorted()
    }

    func validateOperationID(_ id: String) throws {
        guard !id.isEmpty, !id.contains("/"), !id.contains(".."), id.utf8.count < 100 else {
            throw LibraryAssetError.invalidPayload("illegal operation id '\(id)'")
        }
    }

    func currentRevision(_ db: LibraryAssetDatabase, datasetID: String) throws -> Int? {
        try db.query("SELECT current_revision FROM assets WHERE asset_id = ?;", [.text(datasetID)])
            .first?.int("current_revision").map(Int.init)
    }

    /// Removes the superseded revision's registered files after the commit point.
    func finishRevisionCleanup(
        db: LibraryAssetDatabase, operationID: String, payload: ReviseOpPayload, rootURL: URL
    ) throws {
        try removeSupersededRevisionFiles(payload, rootURL: rootURL)
        var done = payload
        done.cleanupPending = false
        try db.transaction {
            try updateOperation(db, id: operationID, state: "committed", payload: try encodeJSON(done))
        }
    }

    func removeSupersededRevisionFiles(_ payload: ReviseOpPayload, rootURL: URL) throws {
        var report = AssetRecoveryReport()
        if payload.oldRelPath != payload.targetRelPath {
            try removeRegisteredFiles(
                rootURL: rootURL, relativeDirectory: payload.oldRelPath, names: payload.oldFiles.map(\.name),
                removeWriterTemps: false, emptyDirectoryCandidates: [payload.oldRelPath], report: &report
            )
        }
        lastRecoveryReport.unknownResidue.append(contentsOf: report.unknownResidue)
    }

    /// Rolls back an unfinished correction. Only files this operation registered are removed; the
    /// target revision directory is touched only while the Dataset still sits at the expected revision
    /// (otherwise that directory may belong to another, committed correction).
    func abortRevise(db: LibraryAssetDatabase, operationID: String, payload: ReviseOpPayload, rootURL: URL) throws {
        try removeUncommittedRevisionFiles(db: db, payload: payload, rootURL: rootURL)
        try db.transaction {
            try updateOperation(db, id: operationID, state: "aborted", payload: try encodeJSON(payload))
        }
    }

    func removeUncommittedRevisionFiles(db: LibraryAssetDatabase, payload: ReviseOpPayload, rootURL: URL) throws {
        var report = AssetRecoveryReport()
        let names = payload.files.map(\.name)
        try removeRegisteredFiles(
            rootURL: rootURL, relativeDirectory: payload.stagingRelPath, names: names,
            removeWriterTemps: true, emptyDirectoryCandidates: [payload.stagingRelPath], report: &report
        )
        if try currentRevision(db, datasetID: payload.datasetID) == payload.expectedRevision {
            try removeRegisteredFiles(
                rootURL: rootURL, relativeDirectory: payload.targetRelPath, names: names,
                removeWriterTemps: true, emptyDirectoryCandidates: [payload.targetRelPath], report: &report
            )
        }
        lastRecoveryReport.unknownResidue.append(contentsOf: report.unknownResidue)
    }
}
