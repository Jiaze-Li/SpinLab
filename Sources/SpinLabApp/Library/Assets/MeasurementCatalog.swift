import Foundation
import SpinLabDomain

// MARK: - WP3 — public measurement catalog (design-11-wp1-source-ingest §3.4)
//
// One read-only query over `assets / sample_asset_links / source_context / dataset_source`.
// It answers "which standard Datasets exist, for which Sample, under which confirmed context",
// and separately "which Sources have no Dataset (Source-only)". It never parses Source bytes,
// never ingests or standardizes, and never guesses: unknown context stays `nil`/`.unknown`.

/// One standard Dataset row with the context of the Source it was made from.
struct MeasurementCatalogEntry: Equatable, Sendable {
    let datasetID: String
    let datasetFormat: String
    let revision: Int
    let sourceID: String
    /// Active owner Sample of the Source. Channels are only ever valid for this Sample.
    let sampleUID: String
    let originalFileName: String
    /// Confirmed workflow of the Source; `nil` = unknown (never guessed from the file name).
    let workflowID: String?
    let workflowOrigin: ContextOrigin
    let conditions: [String: ContextConditionValue]
    /// Confirmed effective channels of the Source–Sample link; `nil` = unconfirmed (never "all").
    let effectiveChannels: [EffectiveChannel]?
    /// Channel IDs recorded on the Dataset's own `dataset_source` dependency (empty for table Datasets).
    let datasetChannelIDs: [String]
    let measuredAt: String?
    let sampleDisplayName: String
    let batchID: String
    let substrate: String
    let sampleNumericTags: [String: Double]
    /// Per-layer numeric Growth values (Tag IDs) of the owner Sample; never flattened across layers.
    /// `nil` when the Batch has no Growth record (legacy values still apply); non-nil means the Batch adopted the contract.
    var growthLayers: [[String: Double]]? = nil
    /// The owner Sample's key (`sample.id`), the same key a V1 sidecar hit carries. Display and
    /// cache key only (numeric display, legends); identity stays `sampleUID`.
    var sampleKey: String = ""
    /// The owner Sample's device table (read-only here), for facts that need to know whether dimensions are entered.
    var deviceGeometry: SampleDeviceGeometry? = nil
    /// When the Dataset got its current revision (ISO 8601); `nil` for one that was never revised.
    var revisedAt: String? = nil
    var measuredAtOrigin: ContextOrigin = .unknown

    var effectiveChannelIDs: [String]? { effectiveChannels?.map(\.id) }

    /// Plain condition values (`key → value`) for display and text matching.
    var conditionValues: [String: String] { conditions.mapValues(\.value) }

    var measuredAtDate: Date? { measuredAt.flatMap { ISO8601DateFormatter().date(from: $0) } }
}

/// A stored Source without any ready Dataset. Valid and managed, but never a Workbench input.
struct MeasurementCatalogSourceOnlyEntry: Equatable, Sendable {
    let sourceID: String
    let sampleUID: String
    let originalFileName: String
    let workflowID: String?
    let standardization: StandardizationState
    let sampleDisplayName: String
    let batchID: String
    var conditions: [String: ContextConditionValue] = [:]
    /// Confirmed channels of the Source for this Sample; `nil` = unconfirmed.
    var effectiveChannels: [EffectiveChannel]? = nil
    var measuredAt: String? = nil
    var measuredAtOrigin: ContextOrigin = .unknown
}

struct MeasurementCatalog: Equatable, Sendable {
    var datasets: [MeasurementCatalogEntry]
    var sourceOnly: [MeasurementCatalogSourceOnlyEntry]
    var decodeIssues: [String] = []
}

/// Filters of a catalog read. Every field is optional; a set field must match exactly.
struct MeasurementCatalogQuery: Equatable, Sendable {
    var sampleUID: String?
    var workflowID: String?
    var datasetFormat: String?
    var datasetID: String?
    /// Every listed condition must be present with an equal (trimmed, case-insensitive) value.
    var conditions: [String: String] = [:]
    /// The Source must have this channel confirmed for its Sample.
    var effectiveChannelID: String?
    var measuredFrom: Date?
    var measuredThrough: Date?

    init(
        sampleUID: String? = nil, workflowID: String? = nil, datasetFormat: String? = nil, datasetID: String? = nil,
        conditions: [String: String] = [:], effectiveChannelID: String? = nil,
        measuredFrom: Date? = nil, measuredThrough: Date? = nil
    ) {
        self.sampleUID = sampleUID
        self.workflowID = workflowID
        self.datasetFormat = datasetFormat
        self.datasetID = datasetID
        self.conditions = conditions
        self.effectiveChannelID = effectiveChannelID
        self.measuredFrom = measuredFrom
        self.measuredThrough = measuredThrough
    }

    func matches(_ entry: MeasurementCatalogEntry) -> Bool {
        if let sampleUID, entry.sampleUID != sampleUID { return false }
        if let datasetID, entry.datasetID != datasetID { return false }
        if let datasetFormat, entry.datasetFormat != datasetFormat { return false }
        if let workflowID {
            // Only a confirmed workflow can satisfy a workflow filter.
            guard entry.workflowOrigin.isConfirmed,
                  WorkflowKey.isSame(entry.workflowID, workflowID) else { return false }
        }
        for (key, wanted) in conditions {
            guard let have = entry.conditions[key], have.origin.isConfirmed,
                  Self.normalized(have.value) == Self.normalized(wanted) else { return false }
        }
        if let effectiveChannelID {
            guard entry.effectiveChannelIDs?.contains(effectiveChannelID) == true else { return false }
        }
        if measuredFrom != nil || measuredThrough != nil {
            // An unknown time never matches a time window.
            guard let date = entry.measuredAtDate else { return false }
            if let measuredFrom, date < measuredFrom { return false }
            if let measuredThrough, date > measuredThrough { return false }
        }
        return true
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

extension LibraryAssetService {

    /// One batched read: every ready Dataset whose Source is actively owned by a Sample that is not in
    /// the Trash, plus the Sources that have no ready Dataset (unless `includeSourceOnly` is false).
    /// No matrix and no Source payload is read. A Dataset, Sample or format filter narrows the read itself,
    /// so a one-Dataset lookup does not load every other Sample of the Library.
    func listMeasurementCatalog(
        query: MeasurementCatalogQuery = MeasurementCatalogQuery(), includeSourceOnly: Bool = true, rootURL: URL
    ) throws -> MeasurementCatalog {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            return MeasurementCatalog(datasets: [], sourceOnly: [])
        }
        var sampleCache: [String: LibrarySample?] = [:]
        func sample(_ uid: String) -> LibrarySample? {
            if let cached = sampleCache[uid] { return cached }
            let loaded = activeSample(uid, rootURL: rootURL)
            sampleCache[uid] = loaded
            return loaded
        }

        // Growth parameters belong to the Batch in a standard Library (design: Sample keeps none); the Batch
        // overrides a Sample value of the same key exactly as the V1 search does.
        var batchTagCache: [String: [String: Double]] = [:]
        func batchNumericTags(_ batchID: String) -> [String: Double] {
            if let cached = batchTagCache[batchID] { return cached }
            let folder = libraryStore.v2BatchDirectoryURL(rootURL, batchID: batchID)
            let tags = libraryStore.batchRecords.listed(in: folder)?.numericTags ?? [:]
            batchTagCache[batchID] = tags
            return tags
        }

        var decodeIssues: [String] = []
        var growthRecordCache: [String: GrowthBatchRecord?] = [:]
        func growthLayers(_ uid: String, batchID: String) -> [[String: Double]]? {
            let record: GrowthBatchRecord?
            if let cached = growthRecordCache[batchID] { record = cached } else {
                do {
                    record = try libraryStore.loadGrowthRecord(batchID: batchID, rootURL: rootURL)
                } catch {
                    let message = "growth record decode failed for batch '\(batchID)': \(error.localizedDescription)"
                    libraryStore.logger.error(.library, "MeasurementCatalog growth record decode failed",
                                              metadata: ["batchID": batchID, "reason": error.localizedDescription])
                    decodeIssues.append(message)
                    record = nil
                }
                growthRecordCache[batchID] = record
            }
            // A Batch without any Growth record has not adopted the contract: legacy values still answer.
            guard let record, !record.growths.isEmpty else { return nil }
            return GrowthSearchFacts.layerNumbers(forSampleUID: uid, in: record)
        }

        var narrowing = ""
        var narrowingParams: [SQLValue] = []
        if let datasetID = query.datasetID { narrowing += " AND d.asset_id = ?"; narrowingParams.append(.text(datasetID)) }
        if let sampleUID = query.sampleUID { narrowing += " AND l.sample_uid = ?"; narrowingParams.append(.text(sampleUID)) }
        if let datasetFormat = query.datasetFormat { narrowing += " AND d.format = ?"; narrowingParams.append(.text(datasetFormat)) }

        let datasetRows = try db.query(
            """
            SELECT d.asset_id AS dataset_id, d.format AS dataset_format, d.current_revision AS revision, d.updated_at AS updated_at,
                   s.asset_id AS source_id, s.original_filename AS file_name, l.sample_uid AS sample_uid,
                   l.effective_channels_json AS channels, dep.signal_locator AS locator,
                   c.workflow_id AS workflow_id, c.workflow_origin AS workflow_origin,
                   c.conditions_json AS conditions_json, c.measured_at AS measured_at, c.measured_at_origin AS measured_origin,
                   o.device_scope AS device_scope, o.mapping_hash AS mapping_hash,
                   \(Self.sharedAcrossSamplesSQL(source: "s", link: "l")) AS shared
            FROM assets d
            JOIN asset_dependencies dep ON dep.consumer_asset_id = d.asset_id AND dep.dependency_kind = 'dataset_source'
            JOIN assets s ON s.asset_id = dep.upstream_asset_id AND s.kind = 'source' AND s.status = 'ready'
            JOIN sample_asset_links l ON l.asset_id = s.asset_id AND l.ownership_status = 'active'
            LEFT JOIN source_context c ON c.source_id = s.asset_id
            LEFT JOIN standardization_outcome o ON o.source_id = s.asset_id
            WHERE d.kind = 'dataset' AND d.status = 'ready'\(narrowing)
            ORDER BY s.created_at, d.asset_id;
            """,
            narrowingParams
        )
        var datasets: [MeasurementCatalogEntry] = []
        for row in datasetRows {
            guard let datasetID = row.string("dataset_id"), let sourceID = row.string("source_id"),
                  let uid = row.string("sample_uid"), let owner = sample(uid) else { continue }
            var conditions: [String: ContextConditionValue]
            do {
                conditions = try decodeJSON([String: ContextConditionValue].self, row.string("conditions_json") ?? "{}")
            } catch {
                let message = "conditions_json decode failed for dataset '\(datasetID)': \(error.localizedDescription)"
                libraryStore.logger.error(.library, "MeasurementCatalog conditions_json decode failed",
                                          metadata: ["datasetID": datasetID, "sourceID": sourceID, "reason": error.localizedDescription])
                decodeIssues.append(message)
                conditions = [:]
            }
            // A mapped Dataset was made from stated facts only; a guess must not come back as one of its conditions.
            if row.string("mapping_hash") != nil { conditions = conditions.filter { $0.value.origin.isScientificFact } }
            let datasetChannelIDs = Self.decodeChannelIDList(row.string("locator")) { reason in
                let message = "locator decode failed for dataset '\(datasetID)': \(reason)"
                self.libraryStore.logger.error(.library, "MeasurementCatalog locator decode failed",
                                               metadata: ["datasetID": datasetID, "sourceID": sourceID, "reason": reason])
                decodeIssues.append(message)
            }
            let storedChannels: [EffectiveChannel]?
            if let channelsJSON = row.string("channels") {
                do {
                    storedChannels = try decodeJSON([EffectiveChannel].self, channelsJSON)
                } catch {
                    let message = "effective_channels_json decode failed for dataset '\(datasetID)': \(error.localizedDescription)"
                    libraryStore.logger.error(.library, "MeasurementCatalog effective_channels_json decode failed",
                                              metadata: ["datasetID": datasetID, "sourceID": sourceID, "reason": error.localizedDescription])
                    decodeIssues.append(message)
                    storedChannels = nil
                }
            } else {
                storedChannels = nil
            }
            let effectiveChannels = Self.resolvedChannelsForDataset(
                storedChannels: storedChannels,
                datasetChannelIDs: datasetChannelIDs,
                deviceScope: row.string("device_scope"), hasExclusiveActiveOwner: row.int("shared") == 0
            )
            // A per-channel Dataset has the device of its own channel.
            if row.string("device_scope") == MeasurementDeviceScope.channelScoped.rawValue, !datasetChannelIDs.isEmpty,
               let channel = effectiveChannels?.first {
                conditions = ChannelDataset.conditions(conditions, channel: channel)
            }
            let entry = MeasurementCatalogEntry(
                datasetID: datasetID, datasetFormat: row.string("dataset_format") ?? "",
                revision: Int(row.int("revision") ?? 1), sourceID: sourceID, sampleUID: uid,
                originalFileName: row.string("file_name") ?? "",
                workflowID: row.string("workflow_id"),
                workflowOrigin: ContextOrigin(rawValue: row.string("workflow_origin") ?? "") ?? .unknown,
                conditions: conditions,
                effectiveChannels: effectiveChannels,
                datasetChannelIDs: datasetChannelIDs,
                measuredAt: row.string("measured_at"),
                sampleDisplayName: owner.displayName, batchID: owner.batchId, substrate: owner.substrateDisplay,
                sampleNumericTags: owner.numericTags.merging(batchNumericTags(owner.batchId)) { _, batch in batch },
                growthLayers: growthLayers(uid, batchID: owner.batchId), sampleKey: owner.id,
                deviceGeometry: owner.deviceGeometry,
                revisedAt: (row.int("revision") ?? 1) > 1 ? row.string("updated_at") : nil,
                measuredAtOrigin: ContextOrigin(rawValue: row.string("measured_origin") ?? "") ?? .unknown
            )
            if query.matches(entry) { datasets.append(entry) }
        }

        guard includeSourceOnly else { return MeasurementCatalog(datasets: datasets, sourceOnly: [], decodeIssues: decodeIssues) }
        let sourceOnlyRows = try db.query(
            """
            SELECT a.asset_id AS source_id, a.original_filename AS file_name, l.sample_uid AS sample_uid,
                   l.effective_channels_json AS channels, c.workflow_id AS workflow_id, c.conditions_json AS conditions_json,
                   c.measured_at AS measured_at, c.measured_at_origin AS measured_origin,
                   o.state AS o_state, o.adapter_id AS o_adapter, o.code AS o_code, o.detail AS o_detail
            FROM assets a
            JOIN sample_asset_links l ON l.asset_id = a.asset_id AND l.ownership_status = 'active'
            LEFT JOIN source_context c ON c.source_id = a.asset_id
            LEFT JOIN standardization_outcome o ON o.source_id = a.asset_id
            WHERE a.kind = 'source' AND a.status = 'ready'
              AND NOT EXISTS (
                SELECT 1 FROM asset_dependencies d JOIN assets x ON x.asset_id = d.consumer_asset_id
                WHERE d.upstream_asset_id = a.asset_id AND d.dependency_kind = 'dataset_source'
                  AND x.kind = 'dataset' AND x.status = 'ready')
            ORDER BY a.created_at, a.asset_id;
            """
        )
        var sourceOnly: [MeasurementCatalogSourceOnlyEntry] = []
        for row in sourceOnlyRows {
            guard let sourceID = row.string("source_id"), let uid = row.string("sample_uid"),
                  let owner = sample(uid) else { continue }
            if let wanted = query.sampleUID, wanted != uid { continue }
            let state: StandardizationState
            switch row.string("o_state") {
            case "standardized": state = .standardized(adapterID: row.string("o_adapter"))
            case "not_standardized": state = .notStandardized(code: row.string("o_code") ?? "", detail: row.string("o_detail") ?? "")
            default: state = .pending
            }
            let sourceConditions: [String: ContextConditionValue]
            if let conditionsJSON = row.string("conditions_json") {
                do {
                    sourceConditions = try decodeJSON([String: ContextConditionValue].self, conditionsJSON)
                } catch {
                    let message = "conditions_json decode failed for source '\(sourceID)': \(error.localizedDescription)"
                    libraryStore.logger.error(.library, "MeasurementCatalog conditions_json decode failed",
                                              metadata: ["sourceID": sourceID, "reason": error.localizedDescription])
                    decodeIssues.append(message)
                    sourceConditions = [:]
                }
            } else {
                sourceConditions = [:]
            }
            let sourceChannels: [EffectiveChannel]?
            if let channelsJSON = row.string("channels") {
                do {
                    sourceChannels = try decodeJSON([EffectiveChannel].self, channelsJSON)
                } catch {
                    let message = "effective_channels_json decode failed for source '\(sourceID)': \(error.localizedDescription)"
                    libraryStore.logger.error(.library, "MeasurementCatalog effective_channels_json decode failed",
                                              metadata: ["sourceID": sourceID, "reason": error.localizedDescription])
                    decodeIssues.append(message)
                    sourceChannels = nil
                }
            } else {
                sourceChannels = nil
            }
            sourceOnly.append(MeasurementCatalogSourceOnlyEntry(
                sourceID: sourceID, sampleUID: uid, originalFileName: row.string("file_name") ?? "",
                workflowID: row.string("workflow_id"), standardization: state, sampleDisplayName: owner.displayName, batchID: owner.batchId,
                conditions: sourceConditions,
                effectiveChannels: sourceChannels,
                measuredAt: row.string("measured_at"), measuredAtOrigin: ContextOrigin(rawValue: row.string("measured_origin") ?? "") ?? .unknown))
        }
        return MeasurementCatalog(datasets: datasets, sourceOnly: sourceOnly, decodeIssues: decodeIssues)
    }

    static func decodeChannelIDList(_ json: String?, onError: ((String) -> Void)? = nil) -> [String] {
        guard let json else { return [] }
        guard let data = json.data(using: .utf8) else {
            onError?("invalid UTF-8")
            return []
        }
        do {
            return try JSONDecoder().decode([String].self, from: data)
        } catch {
            onError?(error.localizedDescription)
            return []
        }
    }
}
