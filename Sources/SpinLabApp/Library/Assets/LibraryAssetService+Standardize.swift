import Foundation
import SpinLabDomain

// MARK: - WP1 step ② — standardization of an already committed Source
//
// Independent of ingest: it reads the stored bytes only through `readSource`, never writes to a
// Source, its context or its ownership, and never decides on plotting. The caller supplies the
// adapter (or none). Its own two-phase transaction covers Dataset rows, the `dataset_source`
// dependency and the outcome row only (design §3.0, §3.2 ②).

extension LibraryAssetService {
    struct StandardizeOpPayload: Codable {
        var sourceID: String
        var adapterID: String?
        var requestHash: String
        var datasets: [IngestDatasetEntry]
        var result: StandardizationResult?
        /// Present only for the mapped route; operations written before schema 4 have none.
        var mapping: MappingBinding? = nil
        /// Set when this unfinished task was answered with a later operation's receipt.
        var answeredByOperationID: String? = nil
    }

    /// What a mapped operation is bound to. A replay or recovery uses this, never the edited rules.
    struct MappingBinding: Codable {
        var requestedProfileID: String?
        var profileID: String?
        var profileHash: String?
        var profileSnapshotJSON: String?
        var contextDigest: String
        var deviceScope: MeasurementDeviceScope?
        /// For a refusal without a selected profile: the profiles that were in force.
        var bookFingerprint: String?
    }

    /// The enabled profiles that apply to this stored file and its confirmed context, for a manual choice.
    /// Anything that stops mapping (no rules, unreadable file) gives none; the standardize step says why.
    func applicableMappingProfiles(
        sourceID: String, adapter: any MeasurementTableLoadingAdapter, rootURL: URL
    ) throws -> [CorrectionProfileChoice] {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            return []
        }
        let context = try mappingContext(db, sourceID: sourceID, record: try sourceContext(db, sourceID: sourceID))
        guard mappingConfiguration.isEnabled(workflowID: context.workflowID),
              case let .loaded(book) = mappingConfiguration.loadBook() else { return [] }
        let recorded = try sourceContext(db, sourceID: sourceID)
        let content = try readSource(db, sourceID: sourceID, rootURL: rootURL)
        let measurement = try adapter.load(sourceBytes: content.bytes, originalFileName: content.originalFileName)
        try MeasurementMappingSelector.preflight(measurement)
        let applies = try MeasurementMappingSelector.applicability(
            book: book, measurement: measurement, originalFileName: content.originalFileName,
            filenameRules: mappingConfiguration.filenameRules(), context: context
        )
        return try book.profiles.filter { applies($0) && StandardizationDisposition.allows(profileID: $0.id, in: recorded) }.map {
            CorrectionProfileChoice(
                id: $0.id, displayName: $0.displayName, workflowID: $0.applicability.requiredWorkflowID,
                contentHash: try $0.contentHash()
            )
        }
    }

    /// - Parameter mappingProfileID: manual profile choice for the mapped route; it passes the same
    ///   applicability and validity checks as the automatic selection.
    @discardableResult
    func standardizeSource(
        sourceID: String, adapter: (any AssetStandardizationAdapter)?, operationID: String, rootURL: URL,
        mappingProfileID: String? = nil
    ) throws -> StandardizationResult {
        try requireV2(rootURL)
        try requireWritable(rootURL)

        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }

        guard let db = try LibraryAssetDatabase.open(
            rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager
        ) else { throw LibraryAssetError.assetNotFound(sourceID) }
        _ = try recoverPending(db: db, rootURL: rootURL)

        let adapterID = adapter?.adapterID
        let requestHash = "\(sourceID)|\(adapterID ?? "none")".sha256Hex

        var interrupted: StandardizeOpPayload?
        if let existing = try operation(db, id: operationID) {
            guard existing.type == "standardize" else { throw LibraryAssetError.operationKindMismatch(operationID) }
            let stored = try decodeJSON(StandardizeOpPayload.self, existing.payload)
            let committed = existing.state == "committed"
            // A finished operation whose Dataset was corrected afterwards still answers with its own
            // historical receipt: the context it was bound to has deliberately moved on.
            if committed, let result = stored.result, case .standardized = result,
               try correctionRevision(db, sourceID: sourceID, afterOperation: stored.answeredByOperationID ?? operationID) != nil {
                guard stored.sourceID == sourceID, stored.adapterID == adapterID,
                      stored.mapping?.requestedProfileID == mappingProfileID else {
                    throw LibraryAssetError.operationRequestMismatch(operationID)
                }
                return result
            }
            if !committed, let settled = try settleByLaterStandardization(
                db, sourceID: sourceID, adapterID: adapterID, interrupted: stored,
                requestedProfileID: mappingProfileID, operationID: operationID
            ) {
                return settled
            }
            if let binding = stored.mapping {
                try requireSameMappedRequest(
                    db, stored: stored, binding: binding, sourceID: sourceID, adapterID: adapterID,
                    requestedProfileID: mappingProfileID, operationID: operationID, committed: committed
                )
            } else {
                guard stored.requestHash == requestHash, mappingProfileID == nil else {
                    throw LibraryAssetError.operationRequestMismatch(operationID)
                }
            }
            if committed, let result = stored.result { return result }
            // An interrupted mapped attempt must not come back after a newer one has been answered.
            if stored.mapping != nil, try hasNewerCommittedAttempt(db, than: operationID, sourceID: sourceID) {
                throw LibraryAssetError.operationRequestMismatch(operationID)
            }
            interrupted = stored
        } else if let settled = try settleByLaterStandardization(
            db, sourceID: sourceID, adapterID: adapterID, interrupted: nil,
            requestedProfileID: mappingProfileID, operationID: operationID
        ) {
            return settled
        }

        let record = try sourceContext(db, sourceID: sourceID)
        let boundToMapping = interrupted?.mapping != nil
        if boundToMapping || (adapter is any MeasurementTableLoadingAdapter && mappingConfiguration.isEnabled(workflowID: record?.workflowID)) {
            guard let tableAdapter = adapter as? any MeasurementTableLoadingAdapter,
                  interrupted == nil || boundToMapping else {
                throw LibraryAssetError.operationRequestMismatch(operationID)
            }
            return try standardizeMapped(
                db, sourceID: sourceID, adapter: tableAdapter, record: record, requestedProfileID: mappingProfileID,
                interrupted: interrupted?.mapping, operationID: operationID, rootURL: rootURL
            )
        }
        guard mappingProfileID == nil else {
            throw LibraryAssetError.invalidPayload("a mapping profile was chosen for a file whose workflow does not use mappings")
        }
        if let rejected = StandardizationDisposition.unmappedRefusal(record) {
            return try recordNotStandardized(db, sourceID: sourceID, adapterID: adapter?.adapterID, operationID: operationID, requestHash: requestHash, code: rejected.code, detail: rejected.detail)
        }

        // Existence, readiness and an intact Library copy are checked through the read contract.
        let content = try readSource(db, sourceID: sourceID, rootURL: rootURL)

        // A standardized Source never gets a second set of Datasets; the same adapter answers with the existing result.
        if let adapterID, let existing = try readyDatasets(db, sourceID: sourceID) {
            let outcome = try db.query("SELECT adapter_id, mapping_hash FROM standardization_outcome WHERE source_id = ?;", [.text(sourceID)]).first
            if let outcome, outcome.string("adapter_id") != adapterID || outcome.string("mapping_hash") != nil { throw LibraryAssetError.alreadyStandardizedWithDifferentMapping(sourceID) }
            return existing
        }

        guard let adapter else {
            return try recordNotStandardized(
                db, sourceID: sourceID, adapterID: nil, operationID: operationID, requestHash: requestHash,
                code: "no_adapter", detail: "no adapter is registered for this file"
            )
        }

        let items: [StandardizedDatasetItem]
        do {
            items = try adapter.standardize(sourceBytes: content.bytes, originalFileName: content.originalFileName)
        } catch let rejected as StandardizationRejected {
            return try recordNotStandardized(
                db, sourceID: sourceID, adapterID: adapter.adapterID, operationID: operationID, requestHash: requestHash,
                code: rejected.code, detail: rejected.detail
            )
        }
        guard !items.isEmpty else {
            return try recordNotStandardized(
                db, sourceID: sourceID, adapterID: adapter.adapterID, operationID: operationID, requestHash: requestHash,
                code: "no_datasets", detail: "the adapter produced no dataset"
            )
        }
        return try commitDatasets(
            db, items: items, sourceID: sourceID, adapterID: adapter.adapterID, operationID: operationID,
            requestHash: requestHash, mapping: nil, rootURL: rootURL
        )
    }

    /// An unfinished task (interrupted, or stopped between ingest and standardization) whose Source was
    /// successfully standardized by a later operation. The same intent is answered with that receipt
    /// and bound to this ID; anything else is a conflict no retry can resolve. `nil` = no later success.
    private func settleByLaterStandardization(
        _ db: LibraryAssetDatabase, sourceID: String, adapterID: String?, interrupted: StandardizeOpPayload?,
        requestedProfileID: String?, operationID: String
    ) throws -> StandardizationResult? {
        // The task started where its interrupted record sits, else where its ingest was committed.
        let anchor: String
        if interrupted != nil {
            anchor = operationID
        } else if operationID.hasSuffix(Self.standardizeOperationSuffix) {
            anchor = String(operationID.dropLast(Self.standardizeOperationSuffix.count))
            // Only the committed ingest of this very Source can vouch for a task that never started.
            guard let ingest = try operation(db, id: anchor), ingest.type == "ingest_source", ingest.state == "committed",
                  let receipt = try decodeJSON(SourceIngestOpPayload.self, ingest.payload).result else { return nil }
            guard receipt.sourceID == sourceID else { throw LibraryAssetError.operationRequestMismatch(operationID) }
        } else {
            return nil
        }
        let rows = try db.query(
            """
            SELECT operation_id, payload_json FROM asset_operations
            WHERE op_type = 'standardize' AND state = 'committed' AND operation_id != ?
              AND rowid > (SELECT rowid FROM asset_operations WHERE operation_id = ?)
            ORDER BY rowid;
            """,
            [.text(operationID), .text(anchor)]
        )
        var found: (id: String, payload: StandardizeOpPayload)?
        for row in rows {
            guard let id = row.string("operation_id"), let json = row.string("payload_json") else { continue }
            let payload = try decodeJSON(StandardizeOpPayload.self, json)
            guard payload.sourceID == sourceID, case .standardized = payload.result else { continue }
            found = (id, payload)
            break
        }
        let later = found?.payload
        guard let found, let later, let result = later.result, try readyDatasets(db, sourceID: sourceID) != nil else { return nil }

        var sameIntent = later.adapterID == adapterID && (requestedProfileID == nil || requestedProfileID == later.mapping?.profileID)
        if let interrupted {
            guard interrupted.sourceID == sourceID else { throw LibraryAssetError.operationRequestMismatch(operationID) }
            sameIntent = sameIntent && interrupted.adapterID == adapterID
                && interrupted.mapping?.requestedProfileID == requestedProfileID
            if let bound = interrupted.mapping {
                sameIntent = sameIntent && bound.contextDigest == later.mapping?.contextDigest
                    && (bound.profileHash == nil || bound.profileHash == later.mapping?.profileHash)
            } else {
                sameIntent = sameIntent && later.mapping == nil
            }
        }
        guard sameIntent else { throw LibraryAssetError.standardizationSuperseded(sourceID) }
        var binding = later.mapping
        binding?.requestedProfileID = requestedProfileID
        let payload = StandardizeOpPayload(
            sourceID: sourceID, adapterID: adapterID,
            requestHash: interrupted?.requestHash ?? later.requestHash, datasets: [], result: result, mapping: binding,
            answeredByOperationID: later.answeredByOperationID ?? found.id
        )
        // The later operation's receipt is copied; Datasets, outcome and revision are left as they are.
        // The row is re-inserted so it sits after the work it was answered by.
        try db.transaction {
            try db.execute("DELETE FROM asset_operations WHERE operation_id = ? AND state = 'aborted';", [.text(operationID)])
            try discardSupersededFollowups(db, sourceID: sourceID, currentOperationID: operationID)
            try db.execute(
                "DELETE FROM coordinator_followup WHERE standardize_operation_id = ? AND state = 'pending';", [.text(operationID)]
            )
            try insertOperation(db, id: operationID, type: "standardize", state: "committed", payload: try encodeJSON(payload))
        }
        return result
    }

    private func hasNewerCommittedAttempt(_ db: LibraryAssetDatabase, than operationID: String, sourceID: String) throws -> Bool {
        try db.query(
            """
            SELECT payload_json FROM asset_operations
            WHERE op_type = 'standardize' AND state = 'committed'
              AND rowid > (SELECT rowid FROM asset_operations WHERE operation_id = ?);
            """,
            [.text(operationID)]
        ).contains { row in
            guard let json = row.string("payload_json") else { return false }
            return try decodeJSON(StandardizeOpPayload.self, json).sourceID == sourceID
        }
    }

    private func readyDatasets(_ db: LibraryAssetDatabase, sourceID: String) throws -> StandardizationResult? {
        let rows = try db.query(
            """
            SELECT a.asset_id, a.current_revision FROM assets a
            JOIN asset_dependencies d ON d.consumer_asset_id = a.asset_id
            WHERE d.upstream_asset_id = ? AND d.dependency_kind = 'dataset_source' AND a.kind = 'dataset' AND a.status = 'ready'
            ORDER BY a.created_at, d.rowid;
            """,
            [.text(sourceID)]
        )
        guard !rows.isEmpty else { return nil }
        return .standardized(
            datasetIDs: rows.compactMap { $0.string("asset_id") },
            datasetRevision: Int(rows.first?.int("current_revision") ?? 1)
        )
    }

    // MARK: Mapped route (Task 11 P2a)

    private static func mappedRequestHash(sourceID: String, adapterID: String, binding: MappingBinding) -> String {
        "\(sourceID)|\(adapterID)|\(binding.profileID ?? "-")|\(binding.profileHash ?? "-")|\(binding.contextDigest)".sha256Hex
    }

    private static func fingerprint(_ book: MeasurementMappingBook) throws -> String {
        try book.profiles.map { try $0.contentHash() }.sorted().joined(separator: ",").sha256Hex
    }

    private func mappingContext(_ db: LibraryAssetDatabase, sourceID: String, record: SourceContextRecord?) throws -> MeasurementMappingContext {
        MeasurementMappingContext(record: record, effectiveChannels: try storedChannels(db, sourceID: sourceID))
    }

    /// Same operation ID means the same request: same Source, adapter, manual choice, confirmed
    /// context and rules. A committed receipt is answered without re-reading an unreadable book.
    private func requireSameMappedRequest(
        _ db: LibraryAssetDatabase, stored: StandardizeOpPayload, binding: MappingBinding, sourceID: String,
        adapterID: String?, requestedProfileID: String?, operationID: String, committed: Bool
    ) throws {
        let context = try mappingContext(db, sourceID: sourceID, record: try sourceContext(db, sourceID: sourceID))
        guard stored.sourceID == sourceID, let adapterID, stored.adapterID == adapterID,
              binding.requestedProfileID == requestedProfileID, try context.digest() == binding.contextDigest else {
            throw LibraryAssetError.operationRequestMismatch(operationID)
        }
        // An interrupted operation is completed from its bound snapshot; the rules are not read again.
        guard committed, let book = mappingConfiguration.loadBook().book else { return }
        if let profileID = binding.profileID {
            guard try book.profiles.first(where: { $0.id == profileID })?.contentHash() == binding.profileHash else {
                throw LibraryAssetError.operationRequestMismatch(operationID)
            }
        } else if try Self.fingerprint(book) != binding.bookFingerprint {
            throw LibraryAssetError.operationRequestMismatch(operationID)
        }
    }

    private func standardizeMapped(
        _ db: LibraryAssetDatabase, sourceID: String, adapter: any MeasurementTableLoadingAdapter,
        record: SourceContextRecord?, requestedProfileID: String?, interrupted: MappingBinding?,
        operationID: String, rootURL: URL
    ) throws -> StandardizationResult {
        let content = try readSource(db, sourceID: sourceID, rootURL: rootURL)
        guard let owner = try sourceOwnership(db, sourceID: sourceID), !owner.isHistorical else {
            throw LibraryAssetError.ownershipViolation("source '\(sourceID)' has no active sample owner")
        }
        let context = try mappingContext(db, sourceID: sourceID, record: record)
        var binding = MappingBinding(requestedProfileID: requestedProfileID, contextDigest: try context.digest())
        let existing = try readyDatasets(db, sourceID: sourceID)

        func refuse(_ rejected: StandardizationRejected) throws -> StandardizationResult {
            // A refusal never relabels an existing Dataset as the result of this request.
            guard existing == nil else { throw LibraryAssetError.alreadyStandardizedWithDifferentMapping(sourceID) }
            return try recordNotStandardized(
                db, sourceID: sourceID, adapterID: adapter.adapterID, operationID: operationID,
                requestHash: Self.mappedRequestHash(sourceID: sourceID, adapterID: adapter.adapterID, binding: binding),
                code: rejected.code, detail: rejected.detail, mapping: binding
            )
        }

        let measurement: LoadedMeasurement
        let profile: MeasurementMappingProfile
        let datasets: [SlicedStandardizedDataset]
        let notices: [String]
        do {
            if let snapshot = interrupted?.profileSnapshotJSON {
                profile = try decodeJSON(MeasurementMappingProfile.self, snapshot)
                measurement = try adapter.load(sourceBytes: content.bytes, originalFileName: content.originalFileName)
                try MeasurementMappingSelector.preflight(measurement)
            } else {
                let allowedProfileID = try StandardizationDisposition.resolve(record, requested: requestedProfileID)
                let loaded = mappingConfiguration.loadBook()
                if let book = loaded.book { binding.bookFingerprint = try Self.fingerprint(book) }
                measurement = try adapter.load(sourceBytes: content.bytes, originalFileName: content.originalFileName)
                try MeasurementMappingSelector.preflight(measurement)
                guard case let .loaded(book) = loaded else {
                    if case let .failed(code, detail) = loaded { throw StandardizationRejected(code: code, detail: detail) }
                    throw StandardizationRejected(code: "mapping_book_unavailable", detail: "no Mapping Book")
                }
                profile = try MeasurementMappingSelector.select(
                    book: book, measurement: measurement, originalFileName: content.originalFileName,
                    filenameRules: mappingConfiguration.filenameRules(), context: context, requestedProfileID: allowedProfileID
                )
            }
            binding.profileID = profile.id
            binding.profileHash = try profile.contentHash()
            binding.profileSnapshotJSON = try profile.canonicalJSON()
            binding.deviceScope = profile.deviceScope

            if existing != nil {
                let same = try db.query(
                    """
                    SELECT 1 AS present FROM standardization_outcome
                    WHERE source_id = ? AND adapter_id = ? AND mapping_hash = ? AND context_digest = ?;
                    """,
                    [.text(sourceID), .text(adapter.adapterID), .text(binding.profileHash!), .text(binding.contextDigest)]
                )
                guard !same.isEmpty, let existing else { throw LibraryAssetError.alreadyStandardizedWithDifferentMapping(sourceID) }
                try recordExistingResult(
                    db, result: existing, sourceID: sourceID, adapterID: adapter.adapterID, operationID: operationID, mapping: binding
                )
                return existing
            }
            if profile.deviceScope == .singleDevice, try isSharedAcrossSamples(db, sourceID: sourceID, sampleUID: owner.sampleUID) {
                throw StandardizationRejected(code: "channel_conflict", detail: "the same file belongs to several Samples, so it is not a single-device file")
            }
            let built = try MeasurementStandardizer.standardizeAllWithNotices(measurement: measurement, profile: profile, context: context, appliedAt: Self.timestamp())
            datasets = built.datasets; notices = MeasurementStandardizer.channelNotices(measurement: measurement, profile: profile, context: context) + built.notices
        } catch let rejected as StandardizationRejected {
            return try refuse(rejected)
        }
        return try commitDatasets(
            db,
            items: try datasets.map { try $0.item() },
            sourceID: sourceID, adapterID: adapter.adapterID, operationID: operationID,
            requestHash: Self.mappedRequestHash(sourceID: sourceID, adapterID: adapter.adapterID, binding: binding),
            mapping: binding, notice: notices.isEmpty ? nil : notices.joined(separator: "; "), rootURL: rootURL
        )
    }

    // MARK: Commit

    /// A new mapped operation answered by the existing Datasets still gets its own receipt, so its ID
    /// stays bound to this request. Datasets and the standardization outcome are left as they are.
    private func recordExistingResult(
        _ db: LibraryAssetDatabase, result: StandardizationResult, sourceID: String, adapterID: String,
        operationID: String, mapping: MappingBinding
    ) throws {
        let payload = StandardizeOpPayload(
            sourceID: sourceID, adapterID: adapterID,
            requestHash: Self.mappedRequestHash(sourceID: sourceID, adapterID: adapterID, binding: mapping),
            datasets: [], result: result, mapping: mapping
        )
        try db.transaction {
            try db.execute("DELETE FROM asset_operations WHERE operation_id = ? AND state = 'aborted';", [.text(operationID)])
            try discardSupersededFollowups(db, sourceID: sourceID, currentOperationID: operationID)
            try insertOperation(db, id: operationID, type: "standardize", state: "committed", payload: try encodeJSON(payload))
        }
    }

    private func commitDatasets(
        _ db: LibraryAssetDatabase, items: [StandardizedDatasetItem], sourceID: String, adapterID: String,
        operationID: String, requestHash: String, mapping: MappingBinding?, notice: String? = nil, rootURL: URL
    ) throws -> StandardizationResult {
        for item in items { try validateFileNames(item.content.files) }

        var datasetItems: [(entry: IngestDatasetEntry, files: [StandardizedFile], byteSize: Int64)] = []
        for item in items {
            let datasetID = "dst_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            let datasetRel = "storage/\(datasetID)/rev_1"
            let entries = item.content.files.map(AssetFileEntry.make)
            datasetItems.append((
                entry: IngestDatasetEntry(
                    datasetID: datasetID, format: item.content.format, datasetRelPath: datasetRel,
                    files: entries, signalLocatorJSON: try encodeJSON(item.signalLocators), sliceKey: item.sliceKey
                ),
                files: item.content.files,
                byteSize: entries.reduce(Int64(0)) { $0 + Int64($1.size) }
            ))
        }
        var payload = StandardizeOpPayload(
            sourceID: sourceID, adapterID: adapterID, requestHash: requestHash,
            datasets: datasetItems.map(\.entry), result: nil, mapping: mapping
        )

        // Transaction 1: intent and Dataset staging rows. The Source is not touched.
        try db.transaction {
            try db.execute("DELETE FROM asset_operations WHERE operation_id = ? AND state = 'aborted';", [.text(operationID)])
            try insertOperation(db, id: operationID, type: "standardize", state: "pending", payload: try encodeJSON(payload))
            let now = Self.timestamp()
            for item in datasetItems {
                try insertAsset(
                    db, id: item.entry.datasetID, kind: "dataset", format: item.entry.format, status: "staging",
                    relPath: item.entry.datasetRelPath, revision: 1, sha256: AssetHashing.digest(of: item.entry.files),
                    byteSize: item.byteSize, originalFilename: nil, files: item.entry.files, now: now
                )
            }
        }
        for item in datasetItems {
            try writeFiles(item.files, toRelativeDirectory: item.entry.datasetRelPath, rootURL: rootURL)
            try verifyFiles(item.entry.files, relativeDirectory: item.entry.datasetRelPath, rootURL: rootURL)
        }
        try fault(.standardizeAfterWritten)
        try fault(.standardizeBeforeCommit)

        let result = StandardizationResult.standardized(datasetIDs: datasetItems.map(\.entry.datasetID), datasetRevision: 1)
        payload.result = result
        try db.transaction {
            let now = Self.timestamp()
            let ids = datasetItems.map(\.entry.datasetID)
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            try db.execute(
                "UPDATE assets SET status = 'ready', updated_at = ? WHERE asset_id IN (\(marks)) AND status = 'staging';",
                [.text(now)] + ids.map { .text($0) }
            )
            for item in datasetItems {
                try db.execute(
                    "INSERT INTO asset_dependencies(consumer_asset_id, upstream_asset_id, dependency_kind, signal_locator, slice_key) VALUES (?, ?, 'dataset_source', ?, ?);",
                    [.text(item.entry.datasetID), .text(sourceID), .text(item.entry.signalLocatorJSON), .optionalText(item.entry.sliceKey)]
                )
            }
            try upsertOutcome(
                db, sourceID: sourceID, adapterID: adapterID, state: "standardized", code: nil, detail: notice,
                mapping: mapping, now: now
            )
            try discardSupersededFollowups(db, sourceID: sourceID, currentOperationID: operationID)
            try updateOperation(db, id: operationID, state: "committed", payload: try encodeJSON(payload))
        }
        try fault(.standardizeAfterCommit)
        return result
    }

    private func recordNotStandardized(
        _ db: LibraryAssetDatabase, sourceID: String, adapterID: String?, operationID: String,
        requestHash: String, code: String, detail: String, mapping: MappingBinding? = nil
    ) throws -> StandardizationResult {
        // Existing Datasets are never contradicted: a later refusal does not overwrite a standardized outcome.
        if let existing = try readyDatasets(db, sourceID: sourceID) { return existing }
        let result = StandardizationResult.notStandardized(code: code, detail: detail)
        let payload = StandardizeOpPayload(
            sourceID: sourceID, adapterID: adapterID, requestHash: requestHash, datasets: [], result: result, mapping: mapping
        )
        try db.transaction {
            let now = Self.timestamp()
            try db.execute("DELETE FROM asset_operations WHERE operation_id = ? AND state = 'aborted';", [.text(operationID)])
            try upsertOutcome(
                db, sourceID: sourceID, adapterID: adapterID, state: "not_standardized", code: code, detail: detail,
                mapping: mapping, now: now
            )
            try discardSupersededFollowups(db, sourceID: sourceID, currentOperationID: operationID)
            try insertOperation(db, id: operationID, type: "standardize", state: "committed", payload: try encodeJSON(payload))
        }
        return result
    }

    func upsertOutcome(
        _ db: LibraryAssetDatabase, sourceID: String, adapterID: String?, state: String, code: String?, detail: String?,
        mapping: MappingBinding?, now: String
    ) throws {
        try db.execute(
            """
            INSERT INTO standardization_outcome(source_id, adapter_id, state, code, detail, attempted_at,
                mapping_id, mapping_hash, context_digest, device_scope)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(source_id) DO UPDATE SET adapter_id = excluded.adapter_id, state = excluded.state,
                code = excluded.code, detail = excluded.detail, attempted_at = excluded.attempted_at,
                mapping_id = excluded.mapping_id, mapping_hash = excluded.mapping_hash,
                context_digest = excluded.context_digest, device_scope = excluded.device_scope;
            """,
            [
                .text(sourceID), .optionalText(adapterID), .text(state), .optionalText(code), .optionalText(detail), .text(now),
                .optionalText(mapping?.profileID), .optionalText(mapping?.profileHash), .optionalText(mapping?.contextDigest),
                .optionalText(mapping?.deviceScope?.rawValue)
            ]
        )
    }

    /// A newer attempt replaces what an interrupted, never committed one wanted to do afterwards.
    func discardSupersededFollowups(_ db: LibraryAssetDatabase, sourceID: String, currentOperationID: String) throws {
        try db.execute(
            """
            DELETE FROM coordinator_followup
            WHERE source_id = ? AND state = 'pending' AND standardize_operation_id != ?
              AND NOT EXISTS (SELECT 1 FROM asset_operations o
                WHERE o.operation_id = coordinator_followup.standardize_operation_id AND o.state = 'committed');
            """,
            [.text(sourceID), .text(currentOperationID)]
        )
    }

    /// Rolls back an unfinished standardization: only Dataset staging rows and files. The Source stays.
    func abortStandardize(db: LibraryAssetDatabase, operationID: String, payload: StandardizeOpPayload, rootURL: URL) throws {
        var report = AssetRecoveryReport()
        for entry in payload.datasets {
            try removeRegisteredFiles(
                rootURL: rootURL, relativeDirectory: entry.datasetRelPath, names: entry.files.map(\.name),
                removeWriterTemps: true,
                emptyDirectoryCandidates: [entry.datasetRelPath, "storage/\(entry.datasetID)"], report: &report
            )
        }
        try db.transaction {
            for entry in payload.datasets {
                try db.execute("DELETE FROM assets WHERE asset_id = ? AND status = 'staging';", [.text(entry.datasetID)])
            }
            try updateOperation(db, id: operationID, state: "aborted", payload: try encodeJSON(payload))
        }
        lastRecoveryReport.unknownResidue.append(contentsOf: report.unknownResidue)
    }
}
