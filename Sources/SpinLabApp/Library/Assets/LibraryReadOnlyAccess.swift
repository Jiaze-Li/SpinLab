// Read-only Library query, conflict detection, and verified raw-file copy for Stage 1 of #1012.
import Foundation
import SpinLabCore
import SpinLabDomain

struct ProvenancedValue: Codable, Equatable, Sendable {
    var value: String?
    var origin: String
    var note: String?

    private enum CodingKeys: String, CodingKey { case value, origin, note }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let value { try container.encode(value, forKey: .value) } else { try container.encodeNil(forKey: .value) }
        try container.encode(origin, forKey: .origin)
        try container.encodeIfPresent(note, forKey: .note)
    }

    static func recorded(_ value: String?, origin: ContextOrigin) -> ProvenancedValue {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else {
            return ProvenancedValue(value: nil, origin: origin.rawValue, note: "未记录")
        }
        return ProvenancedValue(value: trimmed, origin: origin.rawValue, note: nil)
    }

    static func unrecorded() -> ProvenancedValue {
        ProvenancedValue(value: nil, origin: "unrecorded", note: "未记录")
    }
}

struct ConflictSourceRef: Codable, Equatable, Sendable {
    var sourceID: String
    var sha256: String?
    var measuredAt: String?
    var measuredAtOrigin: String
}

struct SourceConflict: Codable, Equatable, Sendable {
    /// `conflict` or `possibleConflictUnknownTime`
    var kind: String
    var sampleUID: String
    var originalFileName: String
    var measuredAt: String?
    var message: String
    var sources: [ConflictSourceRef]
}

struct SourceReadMetadata: Sendable {
    var sourceID: String
    var sampleUID: String
    var originalFileName: String
    var sha256: String?
    var workflowID: String?
    var workflowOrigin: ContextOrigin
    var measuredAt: String?
    var measuredAtOrigin: ContextOrigin
    var standardization: StandardizationState
}

struct VerifiedSourceCopy: Sendable {
    var metadata: SourceReadMetadata
    var bytes: Data
    var sha256: String
}

struct LibraryQueryReport: Codable, Equatable, Sendable {
    struct SampleSummary: Codable, Equatable, Sendable {
        var sampleUID: String
        var sampleKey: String
        var displayName: String
        var batchID: String
        var substrate: ProvenancedValue
        var metadata: [String: ProvenancedValue]
        var numericTags: [String: Double]
        var growthLayers: [[String: Double]]?
        var sourceCount: Int
        var datasetCount: Int
        var sourceOnlyCount: Int
    }

    struct DatasetRow: Codable, Equatable, Sendable {
        var datasetID: String
        var datasetFormat: String
        var revision: Int
        var revisedAt: ProvenancedValue
        var sourceID: String
        var sourceSHA256: String?
        var sampleUID: String
        var sampleDisplayName: String
        var batchID: String
        var originalFileName: String
        var workflow: ProvenancedValue
        var measuredAt: ProvenancedValue
        var conditions: [String: ProvenancedValue]
        var effectiveChannels: [EffectiveChannel]?
        var datasetChannelIDs: [String]
        var conflictKinds: [String]
    }

    struct SourceOnlyRow: Codable, Equatable, Sendable {
        var sourceID: String
        var sourceSHA256: String?
        var sampleUID: String
        var sampleDisplayName: String
        var batchID: String
        var originalFileName: String
        var workflow: ProvenancedValue
        var measuredAt: ProvenancedValue
        var conditions: [String: ProvenancedValue]
        var effectiveChannels: [EffectiveChannel]?
        var standardizationState: String
        var standardizationDetail: String?
        var copyIssue: String?
        var conflictKinds: [String]
    }

    var schema = "spinlab.library-query/v1"
    var libraryRoot: String
    var samples: [SampleSummary]
    var datasets: [DatasetRow]
    var sourceOnly: [SourceOnlyRow]
    var conflicts: [SourceConflict]
    var decodeIssues: [String]
}

struct LibraryRawFileReceipt: Codable, Equatable, Sendable {
    var schema = "spinlab.library-raw-file/v1"
    var sourceID: String
    var sampleUID: String
    var originalFileName: String
    var outputPath: String
    var byteSize: Int
    var sha256: String
    var verified: Bool
    var workflow: ProvenancedValue
    var measuredAt: ProvenancedValue
    var standardizationState: String
    var standardizationDetail: String?
    var conflicts: [SourceConflict]
}

enum LibrarySourceConflictDetector {
    /// Detects SHA-256 conflicts among active sources of the same sample sharing the same file name.
    /// Same sample + same name + same non-empty measuredAt + different sha256 -> `conflict`.
    /// Same sample + same name + different sha256 + at least one missing measuredAt -> `possibleConflictUnknownTime`.
    static func detect(in sources: [SourceReadMetadata]) -> [SourceConflict] {
        struct Key: Hashable {
            let sampleUID: String
            let fileName: String
        }
        let grouped = Dictionary(grouping: sources) { source in
            Key(
                sampleUID: source.sampleUID,
                fileName: source.originalFileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            )
        }
        var conflicts: [SourceConflict] = []
        for (key, group) in grouped where group.count > 1 {
            let sorted = group.sorted { $0.sourceID < $1.sourceID }
            let displayName = sorted.first?.originalFileName ?? key.fileName
            var emitted = Set<String>()

            // 1. Same non-empty measuredAt with distinct SHA-256 values (or missing SHA-256)
            let withTime = sorted.compactMap { src -> (SourceReadMetadata, String)? in
                guard let t = src.measuredAt?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
                return (src, t)
            }
            let byTime = Dictionary(grouping: withTime, by: { $0.1 })
            for (time, pairs) in byTime.sorted(by: { $0.key < $1.key }) where pairs.count > 1 {
                let members = pairs.map(\.0)
                let nonEmptyHashes = Set(members.compactMap {
                    let h = $0.sha256?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return h.isEmpty ? nil : h
                })
                let hasMissingHash = members.contains { ($0.sha256?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty }
                if nonEmptyHashes.count > 1 || hasMissingHash {
                    let sig = "conflict|\(key.sampleUID)|\(key.fileName)|\(time)"
                    if emitted.insert(sig).inserted {
                        let message = hasMissingHash
                            ? "同一样品、同名、同一测量时间但至少一份内容缺少 SHA-256，无法确认是否一致；程序不替调用者选择"
                            : "同一样品、同名、同一测量时间但内容 SHA-256 不同；程序不替调用者选择"
                        conflicts.append(SourceConflict(
                            kind: "conflict",
                            sampleUID: key.sampleUID,
                            originalFileName: displayName,
                            measuredAt: time,
                            message: message,
                            sources: members.map {
                                ConflictSourceRef(
                                    sourceID: $0.sourceID, sha256: $0.sha256,
                                    measuredAt: $0.measuredAt, measuredAtOrigin: $0.measuredAtOrigin.rawValue
                                )
                            }
                        ))
                    }
                }
            }

            // 2. Missing measuredAt paired with another source of different (or missing) SHA-256
            let missingTime = sorted.filter {
                guard let t = $0.measuredAt?.trimmingCharacters(in: .whitespacesAndNewlines) else { return true }
                return t.isEmpty
            }
            if !missingTime.isEmpty {
                let nonEmptyHashes = Set(sorted.compactMap {
                    let h = $0.sha256?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return h.isEmpty ? nil : h
                })
                let hasMissingHash = sorted.contains { ($0.sha256?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty }
                if nonEmptyHashes.count > 1 || hasMissingHash {
                    conflicts.append(SourceConflict(
                        kind: "possibleConflictUnknownTime",
                        sampleUID: key.sampleUID,
                        originalFileName: displayName,
                        measuredAt: nil,
                        message: "可能冲突，时间未知",
                        sources: sorted.map {
                            ConflictSourceRef(
                                sourceID: $0.sourceID, sha256: $0.sha256,
                                measuredAt: $0.measuredAt, measuredAtOrigin: $0.measuredAtOrigin.rawValue
                            )
                        }
                    ))
                }
            }
        }
        return conflicts.sorted { ($0.sampleUID, $0.originalFileName, $0.kind, $0.measuredAt ?? "") < ($1.sampleUID, $1.originalFileName, $1.kind, $1.measuredAt ?? "") }
    }
}

extension LibraryAssetService {
    func standardizationLabel(_ state: StandardizationState) -> (state: String, detail: String?) {
        switch state {
        case .pending: return ("pending", nil)
        case let .standardized(adapterID): return ("standardized", adapterID)
        case let .notStandardized(code, detail):
            return ("notStandardized", detail.isEmpty ? code : "\(code): \(detail)")
        }
    }

    func activeSourceReadMetadata(sampleUIDs: Set<String>?, rootURL: URL) throws -> [String: SourceReadMetadata] {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            return [:]
        }
        let rows = try db.query(
            """
            SELECT a.asset_id AS source_id, a.original_filename AS file_name, a.sha256 AS sha256,
                   l.sample_uid AS sample_uid,
                   c.workflow_id AS workflow_id, c.workflow_origin AS workflow_origin,
                   c.measured_at AS measured_at, c.measured_at_origin AS measured_origin,
                   o.state AS o_state, o.adapter_id AS o_adapter, o.code AS o_code, o.detail AS o_detail
            FROM assets a
            JOIN sample_asset_links l ON l.asset_id = a.asset_id AND l.ownership_status = 'active'
            LEFT JOIN source_context c ON c.source_id = a.asset_id
            LEFT JOIN standardization_outcome o ON o.source_id = a.asset_id
            WHERE a.kind = 'source' AND a.status = 'ready'
            ORDER BY a.created_at, a.asset_id;
            """
        )
        var result: [String: SourceReadMetadata] = [:]
        for row in rows {
            guard let sourceID = row.string("source_id"), let uid = row.string("sample_uid") else { continue }
            if let sampleUIDs, !sampleUIDs.contains(uid) { continue }
            let state: StandardizationState
            switch row.string("o_state") {
            case "standardized": state = .standardized(adapterID: row.string("o_adapter"))
            case "not_standardized": state = .notStandardized(code: row.string("o_code") ?? "", detail: row.string("o_detail") ?? "")
            default: state = .pending
            }
            result[sourceID] = SourceReadMetadata(
                sourceID: sourceID,
                sampleUID: uid,
                originalFileName: row.string("file_name") ?? "",
                sha256: row.string("sha256"),
                workflowID: row.string("workflow_id"),
                workflowOrigin: ContextOrigin(rawValue: row.string("workflow_origin") ?? "") ?? .unknown,
                measuredAt: row.string("measured_at"),
                measuredAtOrigin: ContextOrigin(rawValue: row.string("measured_origin") ?? "") ?? .unknown,
                standardization: state
            )
        }
        return result
    }

    func readVerifiedSourceCopy(sourceID: String, rootURL: URL) throws -> VerifiedSourceCopy {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager),
              let record = try assetRecord(db, id: sourceID), record.kind == "source" else {
            throw LibraryAssetError.assetNotFound(sourceID)
        }
        guard record.status == "ready" else { throw LibraryAssetError.assetNotReady(sourceID) }
        let content = try readSource(db, sourceID: sourceID, rootURL: rootURL)
        let actualSHA = AssetHashing.sha256Hex(content.bytes)
        // `readSource` already verifies `payload.bin` against `files_json` size/SHA-256; also cross-check `assets.sha256` when present.
        if let expected = record.sha256, actualSHA != expected {
            throw LibraryAssetError.sourceUnavailable("the stored copy SHA-256 does not match the database record")
        }
        let owner = try sourceOwnership(db, sourceID: sourceID)
        let contextRows = try db.query(
            """
            SELECT c.workflow_id AS workflow_id, c.workflow_origin AS workflow_origin,
                   c.measured_at AS measured_at, c.measured_at_origin AS measured_origin,
                   o.state AS o_state, o.adapter_id AS o_adapter, o.code AS o_code, o.detail AS o_detail
            FROM assets a
            LEFT JOIN source_context c ON c.source_id = a.asset_id
            LEFT JOIN standardization_outcome o ON o.source_id = a.asset_id
            WHERE a.asset_id = ?;
            """,
            [.text(sourceID)]
        )
        let row = contextRows.first
        let state: StandardizationState
        switch row?.string("o_state") {
        case "standardized": state = .standardized(adapterID: row?.string("o_adapter"))
        case "not_standardized": state = .notStandardized(code: row?.string("o_code") ?? "", detail: row?.string("o_detail") ?? "")
        default: state = .pending
        }
        return VerifiedSourceCopy(
            metadata: SourceReadMetadata(
                sourceID: sourceID,
                sampleUID: owner?.sampleUID ?? "",
                originalFileName: content.originalFileName,
                sha256: actualSHA,
                workflowID: row?.string("workflow_id"),
                workflowOrigin: ContextOrigin(rawValue: row?.string("workflow_origin") ?? "") ?? .unknown,
                measuredAt: row?.string("measured_at"),
                measuredAtOrigin: ContextOrigin(rawValue: row?.string("measured_origin") ?? "") ?? .unknown,
                standardization: state
            ),
            bytes: content.bytes,
            sha256: actualSHA
        )
    }

    func datasetHashMetadata(datasetID: String, rootURL: URL) throws -> (sha256: String?, files: [AssetFileEntry], revision: Int) {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager),
              let record = try assetRecord(db, id: datasetID), record.kind == "dataset" else {
            throw LibraryAssetError.assetNotFound(datasetID)
        }
        return (record.sha256, record.files, record.currentRevision)
    }
}

enum LibraryReadOnlyQuery {
    static func run(
        sampleFilters: [String], workflowFilter: String?, rootURL: URL, service: LibraryAssetService
    ) throws -> LibraryQueryReport {
        let store = service.libraryStore
        let scan = store.scanIndexFromFilesystem(rootURL: rootURL)
        var decodeIssues = scan.issues
        let activeSamples = scan.index.samples.filter { !$0.isTrashed }

        let normalizedFilters = sampleFilters
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        let matchedSamples = activeSamples.filter { sample in
            guard !normalizedFilters.isEmpty else { return true }
            let fields = [sample.sampleUID ?? "", sample.id, sample.displayName, sample.batchId]
                .map { $0.lowercased() }
            return normalizedFilters.contains { needle in fields.contains { $0 == needle || $0.contains(needle) } }
        }.sorted { ($0.batchId, $0.displayName, $0.sampleUID ?? $0.id) < ($1.batchId, $1.displayName, $1.sampleUID ?? $1.id) }

        let matchedUIDs = Set(matchedSamples.compactMap(\.sampleUID))
        let catalog = try service.listMeasurementCatalog(
            query: MeasurementCatalogQuery(workflowID: workflowFilter), includeSourceOnly: true, rootURL: rootURL
        )
        decodeIssues.append(contentsOf: catalog.decodeIssues)

        let sourceMetaByID = try service.activeSourceReadMetadata(
            sampleUIDs: normalizedFilters.isEmpty ? nil : matchedUIDs, rootURL: rootURL
        )
        let conflicts = LibrarySourceConflictDetector.detect(in: Array(sourceMetaByID.values))
        var conflictKindsBySource: [String: Set<String>] = [:]
        for conflict in conflicts {
            for ref in conflict.sources {
                conflictKindsBySource[ref.sourceID, default: []].insert(conflict.kind)
            }
        }

        let datasetsFiltered = catalog.datasets.filter { entry in
            normalizedFilters.isEmpty || matchedUIDs.contains(entry.sampleUID)
        }
        let sourceOnlyFiltered = catalog.sourceOnly.filter { entry in
            guard normalizedFilters.isEmpty || matchedUIDs.contains(entry.sampleUID) else { return false }
            if let workflowFilter {
                guard let meta = sourceMetaByID[entry.sourceID],
                      meta.workflowOrigin.isConfirmed,
                      WorkflowKey.isSame(meta.workflowID, workflowFilter) else { return false }
            }
            return true
        }

        var statusBySourceID: [String: SourceStatusSummary] = [:]
        for uid in matchedUIDs {
            do {
                for summary in try service.sourceStatusSummaries(forSampleUID: uid, rootURL: rootURL) {
                    statusBySourceID[summary.sourceID] = summary
                }
            } catch {
                decodeIssues.append("source status summary failed for sample '\(uid)': \(error.localizedDescription)")
            }
        }

        let datasetCountsBySample = Dictionary(grouping: datasetsFiltered, by: \.sampleUID).mapValues(\.count)
        let sourceOnlyCountsBySample = Dictionary(grouping: sourceOnlyFiltered, by: \.sampleUID).mapValues(\.count)
        let sourceCountsBySample = Dictionary(grouping: Array(sourceMetaByID.values), by: \.sampleUID).mapValues(\.count)

        var batchTagsCache: [String: [String: Double]] = [:]
        var growthCache: [String: GrowthBatchRecord?] = [:]
        let sampleSummaries: [LibraryQueryReport.SampleSummary] = matchedSamples.map { sample in
            let uid = sample.sampleUID ?? ""
            if sample.sampleUID == nil {
                decodeIssues.append("sample '\(sample.id)' has no recorded sampleUID")
            }
            let batchTags: [String: Double]
            if let cached = batchTagsCache[sample.batchId] { batchTags = cached } else {
                let folder = store.v2BatchDirectoryURL(rootURL, batchID: sample.batchId)
                let loaded = store.batchRecords.listed(in: folder)?.numericTags ?? [:]
                batchTagsCache[sample.batchId] = loaded
                batchTags = loaded
            }
            let growth: GrowthBatchRecord?
            if let cached = growthCache[sample.batchId] { growth = cached } else {
                let loaded: GrowthBatchRecord?
                do {
                    loaded = try store.growth.loadGrowthRecord(batchID: sample.batchId, rootURL: rootURL)
                } catch {
                    decodeIssues.append("growth record decode failed for batch '\(sample.batchId)': \(error.localizedDescription)")
                    loaded = nil
                }
                growthCache[sample.batchId] = loaded
                growth = loaded
            }
            let layers = uid.isEmpty ? nil : growth.flatMap { $0.growths.isEmpty ? nil : $0.layerNumbers(forSampleUID: uid) }
            let metaValues = sample.metadata.mapValues { val -> ProvenancedValue in
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty
                    ? .unrecorded()
                    : ProvenancedValue(value: trimmed, origin: sample.origin ?? "sample", note: nil)
            }
            let substrate = sample.substrateDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            return LibraryQueryReport.SampleSummary(
                sampleUID: uid,
                sampleKey: sample.id,
                displayName: sample.displayName,
                batchID: sample.batchId,
                substrate: substrate.isEmpty
                    ? .unrecorded()
                    : ProvenancedValue(value: substrate, origin: sample.origin ?? "sample", note: nil),
                metadata: metaValues,
                numericTags: sample.numericTags.merging(batchTags) { _, batch in batch },
                growthLayers: layers,
                sourceCount: uid.isEmpty ? 0 : (sourceCountsBySample[uid] ?? 0),
                datasetCount: uid.isEmpty ? 0 : (datasetCountsBySample[uid] ?? 0),
                sourceOnlyCount: uid.isEmpty ? 0 : (sourceOnlyCountsBySample[uid] ?? 0)
            )
        }

        let datasetRows: [LibraryQueryReport.DatasetRow] = datasetsFiltered.map { entry in
            let meta = sourceMetaByID[entry.sourceID]
            return LibraryQueryReport.DatasetRow(
                datasetID: entry.datasetID,
                datasetFormat: entry.datasetFormat,
                revision: entry.revision,
                revisedAt: entry.revisedAt.map { ProvenancedValue(value: $0, origin: "dataset", note: nil) } ?? .unrecorded(),
                sourceID: entry.sourceID,
                sourceSHA256: meta?.sha256,
                sampleUID: entry.sampleUID,
                sampleDisplayName: entry.sampleDisplayName,
                batchID: entry.batchID,
                originalFileName: entry.originalFileName,
                workflow: ProvenancedValue.recorded(entry.workflowID, origin: entry.workflowOrigin),
                measuredAt: ProvenancedValue.recorded(entry.measuredAt, origin: entry.measuredAtOrigin),
                conditions: entry.conditions.mapValues { ProvenancedValue.recorded($0.value, origin: $0.origin) },
                effectiveChannels: entry.effectiveChannels,
                datasetChannelIDs: entry.datasetChannelIDs,
                conflictKinds: Array(conflictKindsBySource[entry.sourceID] ?? []).sorted()
            )
        }

        let sourceOnlyRows: [LibraryQueryReport.SourceOnlyRow] = sourceOnlyFiltered.map { entry in
            let meta = sourceMetaByID[entry.sourceID]
            let status = service.standardizationLabel(entry.standardization)
            let workflowOrigin = meta?.workflowOrigin ?? .unknown
            return LibraryQueryReport.SourceOnlyRow(
                sourceID: entry.sourceID,
                sourceSHA256: meta?.sha256,
                sampleUID: entry.sampleUID,
                sampleDisplayName: entry.sampleDisplayName,
                batchID: entry.batchID,
                originalFileName: entry.originalFileName,
                workflow: ProvenancedValue.recorded(entry.workflowID, origin: workflowOrigin),
                measuredAt: ProvenancedValue.recorded(entry.measuredAt, origin: entry.measuredAtOrigin),
                conditions: entry.conditions.mapValues { ProvenancedValue.recorded($0.value, origin: $0.origin) },
                effectiveChannels: entry.effectiveChannels,
                standardizationState: status.state,
                standardizationDetail: status.detail,
                copyIssue: statusBySourceID[entry.sourceID]?.copyIssue,
                conflictKinds: Array(conflictKindsBySource[entry.sourceID] ?? []).sorted()
            )
        }

        return LibraryQueryReport(
            libraryRoot: rootURL.path,
            samples: sampleSummaries,
            datasets: datasetRows,
            sourceOnly: sourceOnlyRows,
            conflicts: conflicts,
            decodeIssues: decodeIssues
        )
    }
}

enum LibraryReadOnlyRawFile {
    static func run(
        sourceID: String, outputFile: URL, rootURL: URL, service: LibraryAssetService
    ) throws -> LibraryRawFileReceipt {
        let verified = try service.readVerifiedSourceCopy(sourceID: sourceID, rootURL: rootURL)
        let parent = outputFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try AtomicFileWriter().write(verified.bytes, to: outputFile)
        let written = try Data(contentsOf: outputFile)
        let writtenSHA = AssetHashing.sha256Hex(written)
        guard writtenSHA == verified.sha256 else {
            do {
                try FileManager.default.removeItem(at: outputFile)
            } catch {
                throw LibraryAssetError.sourceUnavailable("written copy failed SHA-256 verification and cleanup failed: \(error.localizedDescription)")
            }
            throw LibraryAssetError.sourceUnavailable("written copy failed SHA-256 verification")
        }
        let sampleSources = try service.activeSourceReadMetadata(
            sampleUIDs: verified.metadata.sampleUID.isEmpty ? nil : [verified.metadata.sampleUID],
            rootURL: rootURL
        )
        let conflicts = LibrarySourceConflictDetector.detect(in: Array(sampleSources.values))
            .filter { $0.sources.contains { $0.sourceID == sourceID } }
        let std = service.standardizationLabel(verified.metadata.standardization)
        return LibraryRawFileReceipt(
            sourceID: verified.metadata.sourceID,
            sampleUID: verified.metadata.sampleUID,
            originalFileName: verified.metadata.originalFileName,
            outputPath: outputFile.path,
            byteSize: verified.bytes.count,
            sha256: writtenSHA,
            verified: true,
            workflow: ProvenancedValue.recorded(verified.metadata.workflowID, origin: verified.metadata.workflowOrigin),
            measuredAt: ProvenancedValue.recorded(verified.metadata.measuredAt, origin: verified.metadata.measuredAtOrigin),
            standardizationState: std.state,
            standardizationDetail: std.detail,
            conflicts: conflicts
        )
    }
}
