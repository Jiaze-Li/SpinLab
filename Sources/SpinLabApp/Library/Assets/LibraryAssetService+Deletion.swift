import Foundation

// MARK: - Permanent sample deletion with reference closure, and crash recovery

extension LibraryAssetService {
    struct DeleteAssetEntry: Codable {
        var id: String
        /// Directory that holds the registered files (empty for relation-only assets).
        var dirRel: String
        /// The asset's own top-level directory, removed only when empty.
        var assetDirRel: String
        var files: [String]
    }

    struct DeleteOpPayload: Codable {
        var sampleUIDs: [String]
        var assets: [DeleteAssetEntry]
        var retained: [String]
        var stale: [String]
        var result: PermanentDeletionResult?
    }

    // MARK: Plan

    func planPermanentSampleDeletion(sampleUIDs: [String], rootURL: URL) throws -> PermanentDeletionPlan {
        try requireV2(rootURL)
        let uids = Array(Set(sampleUIDs)).sorted()
        guard !uids.isEmpty else { throw LibraryAssetError.invalidSample("no target sample selected") }
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        for uid in uids {
            try requireTrashed(uid, rootURL: rootURL)
        }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager) else {
            return AssetDeletionPlanner.emptyPlan(sampleUIDs: uids)
        }
        let pending = try db.query("SELECT COUNT(*) AS n FROM asset_operations WHERE state = 'pending';").first?.int("n") ?? 0
        if pending > 0 { throw LibraryAssetError.pendingOperations(Int(pending)) }
        return try AssetDeletionPlanner(db: db).plan(sampleUIDs: uids)
    }

    func requireTrashed(_ uid: String, rootURL: URL) throws {
        guard let sample = try? libraryStore.sampleRecords.read(in: libraryStore.v2SampleDirectoryURL(rootURL, sampleUID: uid)) else {
            throw LibraryAssetError.invalidSample("sample '\(uid)' record is missing or unreadable")
        }
        guard sample.isTrashed else { throw LibraryAssetError.sampleNotTrashed(uid) }
    }

    // MARK: Commit

    func commitPermanentSampleDeletion(
        plan: PermanentDeletionPlan, operationID: String, rootURL: URL
    ) throws -> PermanentDeletionResult {
        try requireV2(rootURL)
        try requireWritable(rootURL)
        try validateOperationID(operationID)
        let uids = Array(Set(plan.sampleUIDs)).sorted()
        guard !uids.isEmpty else { throw LibraryAssetError.invalidSample("no target sample selected") }
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }

        let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager)
        if let db {
            _ = try recoverPending(db: db, rootURL: rootURL)
            if let existing = try operation(db, id: operationID) {
                guard existing.type == "delete_sample" else { throw LibraryAssetError.operationKindMismatch(operationID) }
                if existing.state == "committed", let result = try decodeJSON(DeleteOpPayload.self, existing.payload).result {
                    return result
                }
            }
        }
        for uid in uids {
            try requireTrashed(uid, rootURL: rootURL)
        }

        guard let db else {
            // The asset library was never enabled: there is nothing registered, only the records to remove.
            guard plan.assetsToDelete.isEmpty, plan.retainedAssets.isEmpty else { throw LibraryAssetError.planChanged }
            try removeSampleRecords(sampleUIDs: uids, rootURL: rootURL)
            return PermanentDeletionResult(sampleUIDs: uids, deletedAssetIDs: [], retainedAssetIDs: [])
        }

        return try commitDeletion(db: db, plan: plan, operationID: operationID, rootURL: rootURL) {
            try $0.plan(sampleUIDs: uids)
        }
    }

    // MARK: - Independent Source / Dataset deletion

    func planAssetDeletion(target: AssetDeletionTarget, rootURL: URL) throws -> PermanentDeletionPlan {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager) else {
            throw LibraryAssetError.assetNotFound(target.assetID)
        }
        let pending = try db.query("SELECT COUNT(*) AS n FROM asset_operations WHERE state = 'pending';").first?.int("n") ?? 0
        if pending > 0 { throw LibraryAssetError.pendingOperations(Int(pending)) }
        return try AssetDeletionPlanner(db: db).plan(target: target)
    }

    func commitAssetDeletion(
        target: AssetDeletionTarget,
        plan: PermanentDeletionPlan,
        operationID: String,
        rootURL: URL
    ) throws -> PermanentDeletionResult {
        try requireV2(rootURL)
        try requireWritable(rootURL)
        try validateOperationID(operationID)
        guard plan.sampleUIDs.isEmpty else {
            throw LibraryAssetError.invalidPayload("asset deletion plan must not include sample UIDs")
        }
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }

        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager) else {
            throw LibraryAssetError.assetNotFound(target.assetID)
        }
        _ = try recoverPending(db: db, rootURL: rootURL)
        if let existing = try operation(db, id: operationID) {
            guard existing.type == "delete_assets" else { throw LibraryAssetError.operationKindMismatch(operationID) }
            if existing.state == "committed", let result = try decodeJSON(DeleteOpPayload.self, existing.payload).result {
                return result
            }
        }

        return try commitDeletion(db: db, plan: plan, operationID: operationID, rootURL: rootURL) {
            try $0.plan(target: target)
        }
    }

    private func commitDeletion(
        db: LibraryAssetDatabase, plan: PermanentDeletionPlan, operationID: String, rootURL: URL,
        replan: (AssetDeletionPlanner) throws -> PermanentDeletionPlan
    ) throws -> PermanentDeletionResult {
        var payload = try db.transaction {
            let fresh = try replan(AssetDeletionPlanner(db: db))
            guard fresh.fingerprint == plan.fingerprint, fresh.assetsToDelete == plan.assetsToDelete else {
                throw LibraryAssetError.planChanged
            }
            var payload = DeleteOpPayload(
                sampleUIDs: fresh.sampleUIDs, assets: [], retained: fresh.retainedAssets,
                stale: fresh.staleLiveAssetIDs, result: nil
            )
            for id in fresh.assetsToDelete {
                guard let record = try assetRecord(db, id: id) else { throw LibraryAssetError.planChanged }
                let components = record.storageRelPath.split(separator: "/").map(String.init)
                let assetDir = components.count >= 2 ? components[0] + "/" + components[1] : ""
                payload.assets.append(DeleteAssetEntry(
                    id: id, dirRel: record.files.isEmpty ? "" : record.storageRelPath,
                    assetDirRel: record.files.isEmpty ? "" : assetDir, files: record.files.map(\.name)
                ))
            }
            let operationType = fresh.sampleUIDs.isEmpty ? "delete_assets" : "delete_sample"
            try db.execute("DELETE FROM asset_operations WHERE operation_id = ? AND state = 'aborted';", [.text(operationID)])
            try insertOperation(db, id: operationID, type: operationType, state: "pending", payload: try encodeJSON(payload))
            let now = Self.timestamp()
            for id in fresh.staleLiveAssetIDs {
                try db.execute("UPDATE assets SET live_state = 'stale', updated_at = ? WHERE asset_id = ?;", [.text(now), .text(id)])
            }
            for id in fresh.assetsToDelete {
                try db.execute("UPDATE assets SET status = 'deleting', updated_at = ? WHERE asset_id = ?;", [.text(now), .text(id)])
            }
            return payload
        }
        try fault(.deleteAfterPendingCommit)
        payload.result = PermanentDeletionResult(
            sampleUIDs: payload.sampleUIDs, deletedAssetIDs: payload.assets.map(\.id), retainedAssetIDs: payload.retained
        )
        return try finishDeletion(db: db, operationID: operationID, payload: payload, rootURL: rootURL)
    }

    /// Steps after the pending commit; idempotent so recovery can run them again.
    func finishDeletion(
        db: LibraryAssetDatabase, operationID: String, payload: DeleteOpPayload, rootURL: URL
    ) throws -> PermanentDeletionResult {
        if !payload.sampleUIDs.isEmpty {
            try removeSampleRecords(sampleUIDs: payload.sampleUIDs, rootURL: rootURL)
        }
        try fault(.deleteAfterSampleRemoved)

        var report = AssetRecoveryReport()
        var fileIndex = 0
        for entry in payload.assets where !entry.dirRel.isEmpty {
            for name in entry.files {
                try removeRegisteredFiles(
                    rootURL: rootURL, relativeDirectory: entry.dirRel, names: [name], removeWriterTemps: false,
                    emptyDirectoryCandidates: [], report: &report
                )
                fileIndex += 1
                try fault(.deleteAfterFile(fileIndex))
            }
            try removeRegisteredFiles(
                rootURL: rootURL, relativeDirectory: entry.dirRel, names: [], removeWriterTemps: false,
                emptyDirectoryCandidates: [entry.dirRel, entry.assetDirRel].filter { !$0.isEmpty }, report: &report
            )
        }
        lastRecoveryReport.unknownResidue.append(contentsOf: report.unknownResidue)

        let result = payload.result ?? PermanentDeletionResult(
            sampleUIDs: payload.sampleUIDs, deletedAssetIDs: payload.assets.map(\.id), retainedAssetIDs: payload.retained
        )
        var done = payload
        done.result = result
        let ids = payload.assets.map(\.id)
        try db.transaction {
            if !payload.sampleUIDs.isEmpty {
                let sampleMarks = Array(repeating: "?", count: payload.sampleUIDs.count).joined(separator: ",")
                try db.execute(
                    "UPDATE sample_asset_links SET ownership_status = 'historical' WHERE sample_uid IN (\(sampleMarks));",
                    payload.sampleUIDs.map { .text($0) }
                )
            }
            if !ids.isEmpty {
                let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
                let params = ids.map { SQLValue.text($0) }
                try db.execute("DELETE FROM asset_dependencies WHERE consumer_asset_id IN (\(marks)) OR upstream_asset_id IN (\(marks));", params + params)
                // Schema 3 rows hang off the Source row; they go first (foreign_keys = ON).
                try db.execute("DELETE FROM source_context WHERE source_id IN (\(marks));", params)
                try db.execute("DELETE FROM standardization_outcome WHERE source_id IN (\(marks));", params)
                try db.execute("DELETE FROM context_amendment WHERE source_id IN (\(marks));", params)
                try db.execute("DELETE FROM coordinator_followup WHERE source_id IN (\(marks));", params)
                try db.execute("DELETE FROM sample_asset_links WHERE asset_id IN (\(marks));", params)
                try db.execute("DELETE FROM sample_attachments WHERE attachment_id IN (\(marks));", params)
                try db.execute("DELETE FROM assets WHERE asset_id IN (\(marks)) AND status = 'deleting';", params)
            }
            try updateOperation(db, id: operationID, state: "committed", payload: try encodeJSON(done))
        }
        return result
    }

    func removeSampleRecords(sampleUIDs: [String], rootURL: URL) throws {
        let samplesRoot = libraryStore.v2SamplesDirectoryURL(rootURL)
        for sampleUID in sampleUIDs {
            guard SampleIdentityRule.isValidUID(sampleUID) else { throw LibraryAssetError.unsafePath(sampleUID) }
            let sampleURL = libraryStore.v2SampleDirectoryURL(rootURL, sampleUID: sampleUID)
            guard libraryStore.isPathContained(sampleURL, within: samplesRoot) else {
                throw LibraryAssetError.unsafePath(sampleURL.path)
            }
            do { try libraryStore.sampleRecords.remove(at: sampleURL); try RawPlotStore(rootURL: rootURL, fileManager: fileManager).removeSample(sampleUID: sampleUID) } catch {
                throw LibraryAssetError.cleanupFailed("sample record: \(error.localizedDescription)")
            }
        }
        libraryStore.invalidateNodeCache(at: samplesRoot)
        libraryStore.invalidateNodeCache(at: libraryStore.recordsDirectoryURL(rootURL))
        do {
            _ = try libraryStore.syncIndexFromFilesystem(rootURL: rootURL)
        } catch {
            throw LibraryAssetError.cleanupFailed("index rebuild: \(error.localizedDescription)")
        }
    }

    // MARK: Recovery

    /// Completes or rolls back every unfinished operation. Call when a writable V2 library is opened.
    @discardableResult
    func recoverPendingOperations(rootURL: URL) throws -> AssetRecoveryReport {
        try requireV2(rootURL)
        try requireWritable(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager) else {
            return AssetRecoveryReport()
        }
        return try recoverPending(db: db, rootURL: rootURL)
    }

    @discardableResult
    func recoverPending(db: LibraryAssetDatabase, rootURL: URL) throws -> AssetRecoveryReport {
        var report = AssetRecoveryReport()
        lastRecoveryReport = AssetRecoveryReport()

        let pending = try db.query(
            "SELECT operation_id, op_type, state, payload_json FROM asset_operations WHERE state = 'pending' ORDER BY created_at, operation_id;"
        )
        for row in pending {
            guard let id = row.string("operation_id"), let type = row.string("op_type"),
                  let payloadText = row.string("payload_json") else { continue }
            switch type {
            case "ingest":
                try abortIngest(db: db, operationID: id, payload: decodeJSON(IngestOpPayload.self, payloadText), rootURL: rootURL)
            case "ingest_source":
                try abortSourceIngest(db: db, operationID: id, payload: decodeJSON(SourceIngestOpPayload.self, payloadText), rootURL: rootURL)
            case "standardize":
                try abortStandardize(db: db, operationID: id, payload: decodeJSON(StandardizeOpPayload.self, payloadText), rootURL: rootURL)
            case "revise":
                try abortRevise(db: db, operationID: id, payload: decodeJSON(ReviseOpPayload.self, payloadText), rootURL: rootURL)
            case Self.correctionOperationType:
                try abortCorrection(db: db, operationID: id, payload: decodeJSON(CorrectionOpPayload.self, payloadText), rootURL: rootURL)
            case "plot_publish":
                try abortPlotPublish(db: db, operationID: id, payload: decodeJSON(PlotOpPayload.self, payloadText), rootURL: rootURL)
            case "plot_update":
                try abortPlotUpdate(db: db, operationID: id, payload: decodeJSON(PlotOpPayload.self, payloadText), rootURL: rootURL)
            case SampleAttachmentService.addOperationType:
                try SampleAttachmentService(assets: self).abortAdd(db: db, operationID: id, payloadText: payloadText, rootURL: rootURL)
            case "delete_sample", "delete_assets":
                _ = try finishDeletion(db: db, operationID: id, payload: decodeJSON(DeleteOpPayload.self, payloadText), rootURL: rootURL)
                report.recoveredOperations.append(id)
                continue
            default:
                throw LibraryAssetError.databaseCorrupt("unknown operation type '\(type)'")
            }
            report.abortedOperations.append(id)
        }

        let uncleaned = try db.query(
            "SELECT operation_id, payload_json FROM asset_operations WHERE op_type = 'revise' AND state = 'committed' AND payload_json LIKE '%\"cleanupPending\":true%';"
        )
        for row in uncleaned {
            guard let id = row.string("operation_id"), let payloadText = row.string("payload_json") else { continue }
            try finishRevisionCleanup(db: db, operationID: id, payload: decodeJSON(ReviseOpPayload.self, payloadText), rootURL: rootURL)
            report.recoveredOperations.append(id)
        }

        let uncleanedCorrections = try db.query(
            "SELECT operation_id, payload_json FROM asset_operations WHERE op_type = ? AND state = 'committed' AND payload_json LIKE '%\"cleanupPending\":true%';",
            [.text(Self.correctionOperationType)]
        )
        for row in uncleanedCorrections {
            guard let id = row.string("operation_id"), let payloadText = row.string("payload_json") else { continue }
            try finishCorrectionCleanup(db: db, operationID: id, payload: decodeJSON(CorrectionOpPayload.self, payloadText), rootURL: rootURL)
            report.recoveredOperations.append(id)
        }

        let uncleanedPlots = try db.query(
            "SELECT operation_id, payload_json FROM asset_operations WHERE op_type = 'plot_update' AND state = 'committed' AND payload_json LIKE '%\"cleanupPending\":true%';"
        )
        for row in uncleanedPlots {
            guard let id = row.string("operation_id"), let payloadText = row.string("payload_json") else { continue }
            try finishPlotCleanup(db: db, operationID: id, payload: decodeJSON(PlotOpPayload.self, payloadText), rootURL: rootURL)
            report.recoveredOperations.append(id)
        }

        report.unknownResidue.append(contentsOf: lastRecoveryReport.unknownResidue)
        lastRecoveryReport = report
        return report
    }

    func abortIngest(db: LibraryAssetDatabase, operationID: String, payload: IngestOpPayload, rootURL: URL) throws {
        var report = AssetRecoveryReport()
        if !payload.reusedSource {
            try removeRegisteredFiles(
                rootURL: rootURL, relativeDirectory: payload.sourceRelPath, names: payload.sourceFiles.map(\.name),
                removeWriterTemps: true, emptyDirectoryCandidates: [payload.sourceRelPath], report: &report
            )
        }
        for entry in payload.datasets {
            try removeRegisteredFiles(
                rootURL: rootURL, relativeDirectory: entry.datasetRelPath, names: entry.files.map(\.name),
                removeWriterTemps: true,
                emptyDirectoryCandidates: [entry.datasetRelPath, "storage/\(entry.datasetID)"], report: &report
            )
        }
        try db.transaction {
            var ids = payload.datasets.map(\.datasetID)
            if !payload.reusedSource { ids.append(payload.sourceID) }
            for id in ids {
                try db.execute("DELETE FROM assets WHERE asset_id = ? AND status = 'staging';", [.text(id)])
            }
            try updateOperation(db, id: operationID, state: "aborted", payload: try encodeJSON(payload))
        }
        lastRecoveryReport.unknownResidue.append(contentsOf: report.unknownResidue)
    }
}
