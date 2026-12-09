import Foundation

// MARK: - Task 11 P2a-2 — formal scientific correction of a table Dataset (design-11-p2 §5.2)
//
// The Source bytes are standardized again under an explicitly confirmed context and profile. The
// Source context, channels, audit row, Dataset revision, standardization outcome, dependent Live
// states and the operation receipt are committed in one SQLite transaction, on top of the ordinary
// revision staging/publish/recovery steps. Any refusal leaves everything as it was.

/// Exactly what the user confirmed. It is stored with the operation and binds its ID.
struct DatasetCorrectionRequest: Codable, Equatable, Sendable {
    var sourceID: String
    var datasetID: String
    /// The owning Sample the user was looking at. A correction never changes ownership.
    var sampleUID: String
    var expectedRevision: Int
    /// Digest of the confirmed context the correction started from.
    var expectedContextDigest: String
    /// `nil` = keep.
    var workflowID: String? = nil
    /// Conditions to set; keys not listed keep their stored value.
    var conditions: [String: String] = [:]
    /// The complete new channel list; `nil` = keep.
    var effectiveChannels: [EffectiveChannel]? = nil
    var profileID: String
    var profileHash: String
    /// The user confirmed that the Sample's signals now come from other channels or source columns.
    var confirmsSignalSourceChange: Bool = false
}

struct CorrectionSignalColumn: Codable, Equatable, Sendable {
    let sourceColumnIndex: Int
    let name: String
    let quantity: String
}

/// One independent signal group: a channel and the source columns that carry its Sample signals.
struct CorrectionSignalGroup: Codable, Equatable, Sendable {
    let channel: String
    let columns: [CorrectionSignalColumn]
}

/// Everything a Mapping Profile says about one column, so a change of meaning is visible even when
/// the profile ID and the source columns stay the same.
struct CorrectionColumnMeaning: Codable, Equatable, Sendable {
    let sourceColumnIndex: Int
    let name: String
    let channel: String
    let quantity: String
    /// Unit the values are read as from the original file.
    let sourceUnit: String
    let role: String?
    let harmonic: String
    let component: String?
    let amplitudeBasis: String?
    let valueOrigin: String

    var meaning: String {
        [
            "\(quantity) on \(channel)", "file unit \(sourceUnit)", role.map { "role \($0)" }, harmonic,
            component.map { "component \($0)" }, amplitudeBasis.map { "amplitude \($0)" }, valueOrigin
        ].compactMap { $0 }.joined(separator: ", ")
    }

    var label: String { "Column \(sourceColumnIndex + 1) “\(name)”" }
}

struct CorrectionFacts: Codable, Equatable, Sendable {
    var workflowID: String?
    var conditions: [String: ContextConditionValue]
    var effectiveChannels: [EffectiveChannel]?
    /// `nil` = the Dataset is not mapped (codec version 1).
    var profileID: String?
    var profileHash: String?
    var profileSnapshotJSON: String?
    var signalGroups: [CorrectionSignalGroup]
    var profileVersion: Int? = nil
    /// Every mapped column, including axes and excitation that are not Sample signals.
    var columns: [CorrectionColumnMeaning] = []

    var mappingIdentity: String {
        guard let profileID else { return "not mapped (faithful copy of the file)" }
        let version = profileVersion.map { ", version \($0)" } ?? ""
        let content = profileHash.map { ", content \($0.prefix(12))" } ?? ""
        return profileID + version + content
    }
}

struct DatasetCorrectionPreview: Equatable, Sendable {
    let before: CorrectionFacts
    let after: CorrectionFacts
    let changedFields: [String]
    /// The signals would come from other channels or columns; the request must confirm that.
    let requiresSignalSourceConfirmation: Bool

    /// One line per column whose mapped meaning differs.
    var columnChanges: [String] {
        let old = Dictionary(before.columns.map { ($0.sourceColumnIndex, $0) }, uniquingKeysWith: { first, _ in first })
        let new = Dictionary(after.columns.map { ($0.sourceColumnIndex, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(old.keys).union(new.keys).sorted().compactMap { index in
            let was = old[index]?.meaning, now = new[index]?.meaning
            guard was != now, let label = (new[index] ?? old[index])?.label else { return nil }
            return "\(label): \(was ?? "not mapped") → \(now ?? "not mapped")"
        }
    }
}

struct DatasetCorrectionReceipt: Codable, Equatable, Sendable {
    let sourceID: String
    let datasetID: String
    let previousRevision: Int
    /// The revision this operation committed.
    let revision: Int
    let staleLiveAssetIDs: [String]
    let changedFields: [String]
    /// Revision of the Dataset when the receipt was read; `nil` = it no longer exists. Not stored.
    var currentRevision: Int? = nil

    var isSuperseded: Bool { currentRevision.map { $0 > revision } ?? false }
}

struct CorrectionProfileChoice: Equatable, Sendable, Identifiable {
    let id: String
    let displayName: String
    let workflowID: String
    let contentHash: String
}

/// What a correction starts from, for the user to see before changing anything.
struct DatasetCorrectionState: Equatable, Sendable {
    let sourceID: String
    let datasetID: String
    let sampleUID: String
    let originalFileName: String
    let revision: Int
    let contextDigest: String
    let current: CorrectionFacts
    /// Profiles of the readable Mapping Book whose workflow is enabled.
    let profiles: [CorrectionProfileChoice]
    /// Why no correction can be offered right now; `nil` = it can be tried.
    let unavailableReason: String?
}

extension LibraryAssetService {
    static let correctionOperationType = "correct_dataset"

    struct CorrectionOpPayload: Codable {
        var request: DatasetCorrectionRequest
        var adapterID: String
        var requestHash: String
        /// The profile bound by the first attempt; a retry never reads the rules again.
        var profileSnapshotJSON: String
        var revision: ReviseOpPayload
        var receipt: DatasetCorrectionReceipt?
    }

    private struct CorrectionBinding: Encodable {
        let request: DatasetCorrectionRequest
        let adapterID: String
    }

    private struct CorrectionAudit: Codable {
        var kind = "dataset_correction"
        let datasetID: String
        let fromRevision: Int
        let toRevision: Int
        let changed: [String]
        let confirmedSignalSourceChange: Bool
        let before: CorrectionFacts
        let after: CorrectionFacts
    }

    private struct PreparedCorrection {
        let preview: DatasetCorrectionPreview
        let content: StandardizedDatasetContent
        let record: AssetRecord
        let context: SourceContextRecord
        let storedContext: SourceContextRecord?
        let profile: MeasurementMappingProfile
        let contextDigest: String
    }

    private static func refused(_ code: String, _ detail: String) -> LibraryAssetError {
        .correctionRefused(code: code, detail: detail)
    }

    // MARK: Reads

    /// The current confirmed facts of the table Dataset made from `sourceID`.
    func datasetCorrectionState(sourceID: String, rootURL: URL) throws -> DatasetCorrectionState {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            throw LibraryAssetError.assetNotFound(sourceID)
        }
        let datasetID = try correctableDatasetID(db, sourceID: sourceID)
        guard let record = try assetRecord(db, id: datasetID), let owner = try sourceOwnership(db, sourceID: sourceID),
              let source = try assetRecord(db, id: sourceID) else { throw LibraryAssetError.assetNotFound(sourceID) }
        let stored = try sourceContext(db, sourceID: sourceID)
        let channels = try storedChannels(db, sourceID: sourceID)
        let context = MeasurementMappingContext(record: stored, effectiveChannels: channels)
        var unavailable: String?
        var facts = CorrectionFacts(
            workflowID: context.workflowID, conditions: context.conditions, effectiveChannels: context.effectiveChannels,
            profileID: nil, profileHash: nil, profileSnapshotJSON: nil, signalGroups: []
        )
        if record.format != MeasurementTableCodec.format {
            unavailable = "Scientific correction is only available for table measurements, not for this data type."
        } else if case let .standardized(dataset) = try decodedTable(record, rootURL: rootURL) {
            facts.profileID = dataset.mappingProvenance.profileID
            facts.profileHash = dataset.mappingProvenance.profileContentHash
            facts.profileSnapshotJSON = dataset.mappingProvenance.profileSnapshotJSON
            facts.signalGroups = Self.signalGroups(of: dataset)
            facts.profileVersion = dataset.mappingProvenance.profileVersion
            facts.columns = Self.columnMeanings(of: dataset)
        }
        if owner.isHistorical { unavailable = "The owning Sample was permanently deleted." }
        var profiles: [CorrectionProfileChoice] = []
        if unavailable == nil {
            if mappingConfiguration.enabledWorkflows.isEmpty {
                unavailable = "No measurement mapping is enabled yet, so this dataset cannot be corrected. It is kept unchanged."
            } else {
                switch mappingConfiguration.loadBook() {
                case let .failed(_, detail):
                    unavailable = "The Mapping Book cannot be used: \(detail). The dataset is kept unchanged."
                case let .loaded(book):
                    profiles = try book.profiles.filter { mappingConfiguration.isEnabled(workflowID: $0.applicability.requiredWorkflowID) }
                        .map {
                            CorrectionProfileChoice(
                                id: $0.id, displayName: $0.displayName, workflowID: $0.applicability.requiredWorkflowID,
                                contentHash: try $0.contentHash()
                            )
                        }
                    if profiles.isEmpty { unavailable = "The Mapping Book has no profile for an enabled workflow. The dataset is kept unchanged." }
                }
            }
        }
        return DatasetCorrectionState(
            sourceID: sourceID, datasetID: datasetID, sampleUID: owner.sampleUID,
            originalFileName: source.originalFilename ?? "", revision: record.currentRevision,
            contextDigest: try context.digest(), current: facts, profiles: profiles, unavailableReason: unavailable
        )
    }

    /// Runs every check and the standardization without writing anything.
    func previewDatasetCorrection(
        _ request: DatasetCorrectionRequest, adapter: any MeasurementTableLoadingAdapter, rootURL: URL
    ) throws -> DatasetCorrectionPreview {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            throw LibraryAssetError.assetNotFound(request.sourceID)
        }
        return try prepareCorrection(db, request: try normalized(request), adapter: adapter, snapshot: nil, rootURL: rootURL).preview
    }

    // MARK: Correction

    /// Corrects the scientific interpretation of one table Dataset: same Source, same Dataset ID,
    /// revision + 1. The same operation ID with the same request returns the original receipt; with a
    /// different request it is refused.
    @discardableResult
    func correctSourceAndReviseDataset(
        _ request: DatasetCorrectionRequest, adapter: any MeasurementTableLoadingAdapter, operationID: String, rootURL: URL
    ) throws -> DatasetCorrectionReceipt {
        try requireV2(rootURL)
        try requireWritable(rootURL)
        try validateOperationID(operationID)
        let request = try normalized(request)
        let requestHash = try encodeJSON(CorrectionBinding(request: request, adapterID: adapter.adapterID)).sha256Hex

        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager) else {
            throw LibraryAssetError.assetNotFound(request.sourceID)
        }
        _ = try recoverPending(db: db, rootURL: rootURL)

        var boundSnapshot: String?
        if let existing = try operation(db, id: operationID) {
            guard existing.type == Self.correctionOperationType else { throw LibraryAssetError.operationKindMismatch(operationID) }
            let stored = try decodeJSON(CorrectionOpPayload.self, existing.payload)
            guard stored.requestHash == requestHash else { throw LibraryAssetError.operationRequestMismatch(operationID) }
            if existing.state == "committed", var receipt = stored.receipt {
                receipt.currentRevision = try currentRevision(db, datasetID: receipt.datasetID)
                return receipt
            }
            boundSnapshot = stored.profileSnapshotJSON
        }

        let prepared = try prepareCorrection(db, request: request, adapter: adapter, snapshot: boundSnapshot, rootURL: rootURL)
        if prepared.preview.requiresSignalSourceConfirmation, !request.confirmsSignalSourceChange {
            throw Self.refused("signal_source_unconfirmed", "the signals would come from other channels or columns, which has not been confirmed")
        }
        try validateFileNames(prepared.content.files)

        let next = request.expectedRevision + 1
        var payload = CorrectionOpPayload(
            request: request, adapterID: adapter.adapterID, requestHash: requestHash,
            profileSnapshotJSON: try prepared.profile.canonicalJSON(),
            revision: ReviseOpPayload(
                datasetID: request.datasetID, expectedRevision: request.expectedRevision, nextRevision: next,
                stagingRelPath: "storage/\(request.datasetID)/.staging_\(operationID)",
                targetRelPath: "storage/\(request.datasetID)/rev_\(next)",
                oldRelPath: prepared.record.storageRelPath, files: prepared.content.files.map(AssetFileEntry.make),
                oldFiles: prepared.record.files, cleanupPending: false, result: nil
            ),
            receipt: nil
        )

        // Transaction 1: the bound request and the recovery intent, before any file work.
        try db.transaction {
            try db.execute("DELETE FROM asset_operations WHERE operation_id = ? AND state = 'aborted';", [.text(operationID)])
            try insertOperation(db, id: operationID, type: Self.correctionOperationType, state: "pending", payload: try encodeJSON(payload))
        }
        try stageAndPublishRevision(
            db: db, operationID: operationID, payload: payload.revision, files: prepared.content.files, rootURL: rootURL
        ) {
            try abortCorrection(db: db, operationID: operationID, payload: payload, rootURL: rootURL)
        }
        try fault(.correctionBeforeCommit)

        // Transaction 2: the single commit point of context, Dataset, outcome, audit, dependents and receipt.
        try db.transaction {
            try requireUnchangedTarget(db, request: request)
            let stale = try commitRevisionRows(db, payload: payload.revision)
            let now = Self.timestamp()
            let after = prepared.preview.after
            if prepared.storedContext == nil {
                try insertSourceContext(db, sourceID: request.sourceID, context: .unknown, mtime: nil, now: now)
            }
            try db.execute(
                "UPDATE source_context SET workflow_id = ?, workflow_origin = ?, conditions_json = ? WHERE source_id = ?;",
                [
                    .optionalText(prepared.context.workflowID), .text(prepared.context.workflowOrigin.rawValue),
                    .text(try encodeJSON(prepared.context.conditions)), .text(request.sourceID)
                ]
            )
            if request.effectiveChannels != nil {
                try db.execute(
                    "UPDATE sample_asset_links SET effective_channels_json = ? WHERE asset_id = ?;",
                    [.optionalText(try after.effectiveChannels.map { try encodeJSON($0) }), .text(request.sourceID)]
                )
            }
            try upsertOutcome(
                db, sourceID: request.sourceID, adapterID: adapter.adapterID, state: "standardized", code: nil, detail: nil,
                mapping: MappingBinding(
                    requestedProfileID: request.profileID, profileID: prepared.profile.id,
                    profileHash: try prepared.profile.contentHash(), profileSnapshotJSON: nil,
                    contextDigest: prepared.contextDigest, deviceScope: prepared.profile.deviceScope, bookFingerprint: nil
                ), now: now
            )
            try discardSupersededFollowups(db, sourceID: request.sourceID, currentOperationID: operationID)
            let audit = CorrectionAudit(
                datasetID: request.datasetID, fromRevision: request.expectedRevision, toRevision: next,
                changed: prepared.preview.changedFields,
                confirmedSignalSourceChange: prepared.preview.requiresSignalSourceConfirmation,
                before: prepared.preview.before, after: after
            )
            try db.execute(
                "INSERT INTO context_amendment(source_id, operation_id, request_hash, changes_json, recorded_at) VALUES (?, ?, ?, ?, ?);",
                [.text(request.sourceID), .text(operationID), .text(requestHash), .text(try encodeJSON(audit)), .text(now)]
            )
            payload.receipt = DatasetCorrectionReceipt(
                sourceID: request.sourceID, datasetID: request.datasetID, previousRevision: request.expectedRevision,
                revision: next, staleLiveAssetIDs: stale, changedFields: prepared.preview.changedFields
            )
            payload.revision.cleanupPending = true
            try updateOperation(db, id: operationID, state: "committed", payload: try encodeJSON(payload))
            try fault(.correctionDuringCommit)
        }
        try fault(.reviseAfterCommit)
        try finishCorrectionCleanup(db: db, operationID: operationID, payload: payload, rootURL: rootURL)
        var receipt = payload.receipt!
        receipt.currentRevision = next
        return receipt
    }

    // MARK: Recovery

    func abortCorrection(db: LibraryAssetDatabase, operationID: String, payload: CorrectionOpPayload, rootURL: URL) throws {
        try removeUncommittedRevisionFiles(db: db, payload: payload.revision, rootURL: rootURL)
        try db.transaction {
            try updateOperation(db, id: operationID, state: "aborted", payload: try encodeJSON(payload))
        }
    }

    func finishCorrectionCleanup(db: LibraryAssetDatabase, operationID: String, payload: CorrectionOpPayload, rootURL: URL) throws {
        try removeSupersededRevisionFiles(payload.revision, rootURL: rootURL)
        var done = payload
        done.revision.cleanupPending = false
        try db.transaction {
            try updateOperation(db, id: operationID, state: "committed", payload: try encodeJSON(done))
        }
    }

    /// The current Dataset revision when a correction of `sourceID` was committed after `operationID`.
    func correctionRevision(_ db: LibraryAssetDatabase, sourceID: String, afterOperation operationID: String) throws -> Int? {
        let rows = try db.query(
            """
            SELECT payload_json FROM asset_operations
            WHERE op_type = ? AND state = 'committed'
              AND rowid > (SELECT rowid FROM asset_operations WHERE operation_id = ?);
            """,
            [.text(Self.correctionOperationType), .text(operationID)]
        )
        for row in rows {
            guard let json = row.string("payload_json") else { continue }
            let payload = try decodeJSON(CorrectionOpPayload.self, json)
            if payload.request.sourceID == sourceID {
                return try currentRevision(db, datasetID: payload.request.datasetID) ?? payload.revision.nextRevision
            }
        }
        return nil
    }

    /// Non-nil when the receipt of this standardization is historical because of a later correction.
    func supersedingRevision(standardizeOperationID: String, rootURL: URL) throws -> Int? {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager),
              let existing = try operation(db, id: standardizeOperationID), existing.type == "standardize" else { return nil }
        let payload = try decodeJSON(StandardizeOpPayload.self, existing.payload)
        return try correctionRevision(db, sourceID: payload.sourceID, afterOperation: payload.answeredByOperationID ?? standardizeOperationID)
    }

    // MARK: Checks

    private func normalized(_ request: DatasetCorrectionRequest) throws -> DatasetCorrectionRequest {
        var result = request
        if let channels = request.effectiveChannels {
            guard let list = try normalizedChannels(channels) else {
                throw Self.refused("channels_empty", "a correction cannot clear the channels")
            }
            result.effectiveChannels = list
        }
        let workflow = request.workflowID?.trimmingCharacters(in: .whitespacesAndNewlines)
        result.workflowID = workflow?.nilIfEmptyValue
        result.conditions = [:]
        for (key, value) in request.conditions {
            let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { throw Self.refused("condition_empty", "a condition needs a name and a value") }
            result.conditions[key] = value
        }
        return result
    }

    /// The one table Dataset of a Source. Several Datasets cannot be corrected as one signal set.
    private func correctableDatasetID(_ db: LibraryAssetDatabase, sourceID: String) throws -> String {
        let ids = try db.query(
            """
            SELECT a.asset_id AS id FROM assets a JOIN asset_dependencies d ON d.consumer_asset_id = a.asset_id
            WHERE d.upstream_asset_id = ? AND d.dependency_kind = 'dataset_source' AND a.kind = 'dataset' AND a.status = 'ready';
            """,
            [.text(sourceID)]
        ).compactMap { $0.string("id") }
        guard let id = ids.first else { throw Self.refused("no_dataset", "this file has no standardized dataset to correct") }
        guard ids.count == 1 else { throw Self.refused("several_datasets", "this file has several datasets; merging or splitting them is not supported") }
        return id
    }

    private func requireUnchangedTarget(_ db: LibraryAssetDatabase, request: DatasetCorrectionRequest) throws {
        guard try correctableDatasetID(db, sourceID: request.sourceID) == request.datasetID else {
            throw Self.refused("target_changed", "the dataset of this file is no longer '\(request.datasetID)'")
        }
        guard let owner = try sourceOwnership(db, sourceID: request.sourceID), !owner.isHistorical, owner.sampleUID == request.sampleUID else {
            throw LibraryAssetError.ownershipViolation("source '\(request.sourceID)' is not actively owned by the selected Sample")
        }
        let context = MeasurementMappingContext(
            record: try sourceContext(db, sourceID: request.sourceID),
            effectiveChannels: try storedChannels(db, sourceID: request.sourceID)
        )
        guard try context.digest() == request.expectedContextDigest else {
            throw Self.refused("context_changed", "the scientific information changed since this correction was started")
        }
    }

    private func decodedTable(_ record: AssetRecord, rootURL: URL) throws -> DecodedMeasurementTable {
        var files: [String: Data] = [:]
        try verifyFiles(record.files, relativeDirectory: record.storageRelPath, rootURL: rootURL)
        for entry in record.files {
            files[entry.name] = try Data(contentsOf: storageURL(rootURL: rootURL, relativePath: record.storageRelPath + "/" + entry.name))
        }
        return try VersionedMeasurementTableCodec().decode(files: files)
    }

    private static func columnName(_ column: SemanticDatasetColumn, in dataset: StandardizedTableDataset) -> String {
        let declared = dataset.rawMetadata?.declaredColumnNames ?? []
        return column.rawLabel
            ?? (declared.indices.contains(column.sourceColumnIndex) ? declared[column.sourceColumnIndex] : column.stableSourceKey)
    }

    private static func columnMeanings(of dataset: StandardizedTableDataset) -> [CorrectionColumnMeaning] {
        dataset.columns.compactMap { column in
            guard let semantics = column.semantics else { return nil }
            let harmonic: String
            switch semantics.harmonic {
            case .dc: harmonic = "DC"
            case let .order(order): harmonic = "harmonic \(order)"
            case .unknown: harmonic = "harmonic not confirmed"
            case .unspecified: harmonic = "no harmonic"
            }
            let unit = MeasurementUnitCatalog.symbols.first { $0.value == column.sourceUnit }?.key
            return CorrectionColumnMeaning(
                sourceColumnIndex: column.sourceColumnIndex, name: columnName(column, in: dataset),
                channel: semantics.channelSlot, quantity: semantics.quantity.rawValue, sourceUnit: unit ?? "not declared",
                role: semantics.role?.rawValue, harmonic: harmonic, component: semantics.component?.rawValue,
                amplitudeBasis: semantics.amplitudeBasis?.rawValue, valueOrigin: semantics.valueOrigin.rawValue
            )
        }.sorted { $0.sourceColumnIndex < $1.sourceColumnIndex }
    }

    static func signalGroups(of dataset: StandardizedTableDataset) -> [CorrectionSignalGroup] {
        var groups: [String: [CorrectionSignalColumn]] = [:]
        for column in dataset.columns {
            guard let semantics = column.semantics, semantics.isSampleSignal else { continue }
            groups[semantics.channelSlot, default: []].append(CorrectionSignalColumn(
                sourceColumnIndex: column.sourceColumnIndex, name: columnName(column, in: dataset), quantity: semantics.quantity.rawValue
            ))
        }
        return groups.keys.sorted().map { key in
            CorrectionSignalGroup(channel: key, columns: groups[key]!.sorted { $0.sourceColumnIndex < $1.sourceColumnIndex })
        }
    }

    private func prepareCorrection(
        _ db: LibraryAssetDatabase, request: DatasetCorrectionRequest, adapter: any MeasurementTableLoadingAdapter,
        snapshot: String?, rootURL: URL
    ) throws -> PreparedCorrection {
        guard let record = try assetRecord(db, id: request.datasetID), record.kind == "dataset" else {
            throw LibraryAssetError.assetNotFound(request.datasetID)
        }
        guard record.status == "ready" else { throw LibraryAssetError.assetNotReady(request.datasetID) }
        guard record.format == MeasurementTableCodec.format else {
            throw Self.refused("not_applicable", "scientific correction is only available for table measurements")
        }
        guard record.currentRevision == request.expectedRevision else {
            throw LibraryAssetError.staleRevision(datasetID: record.id, expected: request.expectedRevision, current: record.currentRevision)
        }
        try requireUnchangedTarget(db, request: request)
        try validateSample(request.sampleUID, rootURL: rootURL)

        let storedContext = try sourceContext(db, sourceID: request.sourceID)
        let storedChannelList = try storedChannels(db, sourceID: request.sourceID)
        let currentContext = MeasurementMappingContext(record: storedContext, effectiveChannels: storedChannelList)

        // The candidate keeps stored guesses as guesses; only what was confirmed now becomes `manual`.
        var candidate = storedContext ?? SourceContextRecord(
            sourceID: request.sourceID, workflowID: nil, workflowOrigin: .unknown, conditions: [:], measuredAt: nil,
            measuredAtOrigin: .unknown, sourceMTime: nil, legacyPath: nil, interpretation: [:], recordedAt: ""
        )
        var changed: [String] = []
        if let workflow = request.workflowID, workflow != currentContext.workflowID {
            candidate.workflowID = workflow
            candidate.workflowOrigin = .manual
            changed.append("workflow")
        }
        for (key, value) in request.conditions.sorted(by: { $0.key < $1.key }) where currentContext.conditions[key]?.value != value {
            candidate.conditions[key] = ContextConditionValue(value: value, origin: .manual)
            changed.append("condition:\(key)")
        }
        let channels = request.effectiveChannels ?? storedChannelList
        if request.effectiveChannels != nil, Set(channels ?? []) != Set(storedChannelList ?? []) { changed.append("effectiveChannels") }
        let context = MeasurementMappingContext(record: candidate, effectiveChannels: channels)
        guard mappingConfiguration.isEnabled(workflowID: context.workflowID) else {
            throw Self.refused(
                "mapping_not_enabled",
                context.workflowID.map { "no measurement mapping is enabled for workflow '\($0)'" } ?? "the workflow is not confirmed"
            )
        }

        let old = try decodedTable(record, rootURL: rootURL)
        let content = try readSource(db, sourceID: request.sourceID, rootURL: rootURL)
        let profile: MeasurementMappingProfile
        let dataset: StandardizedTableDataset
        do {
            let measurement = try adapter.load(sourceBytes: content.bytes, originalFileName: content.originalFileName)
            try MeasurementMappingSelector.preflight(measurement)
            if let snapshot {
                profile = try decodeJSON(MeasurementMappingProfile.self, snapshot)
            } else {
                let book: MeasurementMappingBook
                switch mappingConfiguration.loadBook() {
                case let .loaded(loaded): book = loaded
                case let .failed(code, detail): throw StandardizationRejected(code: code, detail: detail)
                }
                profile = try MeasurementMappingSelector.select(
                    book: book, measurement: measurement, originalFileName: content.originalFileName,
                    filenameRules: mappingConfiguration.filenameRules(), context: context,
                    requestedProfileID: try StandardizationDisposition.resolve(storedContext, requested: request.profileID)
                )
            }
            guard profile.id == request.profileID, try profile.contentHash() == request.profileHash else {
                throw StandardizationRejected(code: "mapping_changed", detail: "profile '\(request.profileID)' changed since it was chosen")
            }
            if profile.deviceScope == .singleDevice,
               try isSharedAcrossSamples(db, sourceID: request.sourceID, sampleUID: request.sampleUID) {
                throw StandardizationRejected(code: "channel_conflict", detail: "the same file belongs to several Samples, so it is not a single-device file")
            }
            dataset = try MeasurementStandardizer.standardizeRun(
                sliceKey: try db.sliceKey(ofDataset: request.datasetID),
                measurement: measurement, profile: profile, context: context, appliedAt: Self.timestamp()
            )
        } catch let rejected as StandardizationRejected {
            throw Self.refused(rejected.code, rejected.detail)
        }

        var before = CorrectionFacts(
            workflowID: currentContext.workflowID, conditions: currentContext.conditions,
            effectiveChannels: currentContext.effectiveChannels, profileID: nil, profileHash: nil,
            profileSnapshotJSON: nil, signalGroups: []
        )
        let after = CorrectionFacts(
            workflowID: context.workflowID, conditions: context.conditions, effectiveChannels: context.effectiveChannels,
            profileID: profile.id, profileHash: try profile.contentHash(), profileSnapshotJSON: try profile.canonicalJSON(),
            signalGroups: Self.signalGroups(of: dataset), profileVersion: profile.version,
            columns: Self.columnMeanings(of: dataset)
        )
        let digest = try context.digest()
        let sourcesChanged: Bool
        if case let .standardized(previous) = old {
            before.profileID = previous.mappingProvenance.profileID
            before.profileHash = previous.mappingProvenance.profileContentHash
            before.profileSnapshotJSON = previous.mappingProvenance.profileSnapshotJSON
            before.signalGroups = Self.signalGroups(of: previous)
            before.profileVersion = previous.mappingProvenance.profileVersion
            before.columns = Self.columnMeanings(of: previous)
            if before.profileHash == after.profileHash, try currentContext.digest() == digest {
                throw Self.refused("nothing_to_correct", "the information and the mapping are the same as now")
            }
            guard previous.effectiveContext.deviceScope == profile.deviceScope else {
                throw Self.refused("device_scope_changed", "it cannot be told whether the signals are still the same device")
            }
            guard before.signalGroups.count == after.signalGroups.count else {
                throw Self.refused(
                    "signal_group_count",
                    "the dataset has \(before.signalGroups.count) independent signal group(s), the correction would give \(after.signalGroups.count); splitting, merging or dropping signals is not supported"
                )
            }
            func sources(_ groups: [CorrectionSignalGroup]) -> [String: [Int]] {
                Dictionary(uniqueKeysWithValues: groups.map { ($0.channel, $0.columns.map(\.sourceColumnIndex)) })
            }
            sourcesChanged = sources(before.signalGroups) != sources(after.signalGroups)
        } else {
            // A faithful (unmapped) Dataset asserts no signal meaning; only already confirmed channels bind it.
            if let confirmed = currentContext.effectiveChannels {
                guard confirmed.count == after.signalGroups.count else {
                    throw Self.refused(
                        "signal_group_count",
                        "\(confirmed.count) channel(s) are confirmed, the correction would give \(after.signalGroups.count) signal group(s)"
                    )
                }
                sourcesChanged = Set(confirmed.map(\.id)) != Set(after.signalGroups.map(\.channel))
            } else {
                sourcesChanged = false
            }
        }
        let firstAssignment = before.signalGroups.isEmpty
        if sourcesChanged || firstAssignment || before.effectiveChannels != after.effectiveChannels {
            try requireNotAnotherSamplesSignals(db, request: request, groups: after.signalGroups, rootURL: rootURL)
        }
        if before.profileHash != after.profileHash { changed.append("mapping") }

        return PreparedCorrection(
            preview: DatasetCorrectionPreview(
                before: before, after: after, changedFields: changed, requiresSignalSourceConfirmation: sourcesChanged
            ),
            content: try MeasurementTableCodec.encode(mapped: dataset), record: record, context: candidate,
            storedContext: storedContext, profile: profile, contextDigest: digest
        )
    }

    /// The same file may be stored for several Samples. Signals another Sample holds, or may hold
    /// (its channels are unconfirmed), never become this Sample's signals.
    private func requireNotAnotherSamplesSignals(
        _ db: LibraryAssetDatabase, request: DatasetCorrectionRequest, groups: [CorrectionSignalGroup], rootURL: URL
    ) throws {
        let others = try db.query(
            """
            SELECT o.asset_id AS id FROM assets s JOIN assets o ON o.sha256 = s.sha256 AND o.asset_id != s.asset_id
            JOIN sample_asset_links l ON l.asset_id = o.asset_id AND l.ownership_status = 'active'
            WHERE s.asset_id = ? AND o.kind = 'source' AND o.status = 'ready' AND l.sample_uid != ?;
            """,
            [.text(request.sourceID), .text(request.sampleUID)]
        ).compactMap { $0.string("id") }
        let channels = Set(groups.map(\.channel))
        let columns = Set(groups.flatMap { $0.columns.map(\.sourceColumnIndex) })
        for other in others {
            guard let theirs = try storedChannels(db, sourceID: other) else {
                throw Self.refused("ownership_unclear", "the same file is stored for another Sample whose channels are not confirmed")
            }
            var theirColumns: Set<Int> = []
            if let id = try? correctableDatasetID(db, sourceID: other), let record = try assetRecord(db, id: id),
               record.format == MeasurementTableCodec.format,
               case let .standardized(dataset) = try decodedTable(record, rootURL: rootURL) {
                theirColumns = Set(Self.signalGroups(of: dataset).flatMap { $0.columns.map(\.sourceColumnIndex) })
            }
            guard channels.isDisjoint(with: theirs.map(\.id)), columns.isDisjoint(with: theirColumns) else {
                throw Self.refused("signals_of_another_sample", "these signals belong to another Sample that stores the same file")
            }
        }
    }
}
