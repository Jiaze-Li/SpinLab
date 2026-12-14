import Foundation
import SpinLabCore

// MARK: - Automatic plotting — durable intent, receipts, commit guard (AFM since Task 7, 3ω since #452)
//
// Storage-layer pieces only. The service owns no analysis: it persists the user's intent with the
// ingest commit, answers "is there already a committed publish for this identity", withdraws a
// publish at the commit point when the preset/session changed, and lists unfinished intents.
// Everything runs under the same `commitLock` as every other asset commit. The per-workflow preset
// file and gate are in `LibraryAssetService+AutoPlotPreset.swift`.

/// Persisted with the ingest commit when automation was enabled: which applied preset the user had.
struct AutoPlotIntent: Codable, Equatable, Hashable, Sendable {
    let presetVersionID: String
    /// The workflow whose preset this is; absent for AFM (every intent written before #452 is AFM).
    var workflowID: String? = nil

    var effectiveWorkflowID: String { workflowID ?? AFMAutoPlotPreset.workflowID }
}

/// Stable identity of one automatic plot: what it is drawn from, never the preset. The preset version
/// only decides whether publishing is still allowed, so re-delivery after an Apply hits the same receipt
/// and a plot the user deleted is never redrawn for the same inputs.
enum AutoPlotIdentity {
    static let operationPrefix = "auto-afm-"

    /// AFM: one Dataset at one revision.
    static func operationID(datasetID: String, revision: Int) -> String {
        "\(operationPrefix)\(datasetID)-r\(revision)"
    }

    /// A plot over several Datasets (3ω per device, per Sample): the kind of plot, its subject and the
    /// exact Dataset revisions. New data gives a new identity, so a new plot; the same data never does.
    static func operationID(workflowID: String, kind: String, subject: String, inputs: [PlotInputRef]) -> String {
        let set = inputs.map { "\($0.datasetID)@\($0.revision)#\($0.channelID)" }.sorted().joined(separator: ",")
        let digest = AssetHashing.sha256Hex(Data("\(kind)|\(subject)|\(set)".utf8)).prefix(40)
        return "auto-\(workflowID)-\(kind)-\(digest)"
    }
}

enum AutoPlotPublishOutcome: Equatable, Sendable {
    /// This call made the plot visible.
    case published(PlotCommitResult)
    /// A committed publish for this identity already exists. The plot may since have been deleted by
    /// the user, so no plot ID is reported and nothing is recreated.
    case alreadyPublished
}

/// A committed `plot_publish` row for an operation ID. Rows stay after the plot is deleted.
struct PlotPublishReceipt: Equatable, Sendable {
    let operationID: String
    let result: PlotCommitResult
}

struct PendingAutoPlotIntent: Equatable, Sendable {
    let datasetID: String
    let revision: Int
    let sampleUID: String
    let presetVersionID: String
}

/// A pending follow-up of a workflow that plots per Sample (3ω): the import it belongs to and its Sample.
struct PendingAutoPlotFollowup: Equatable, Hashable, Sendable {
    let standardizeOperationID: String
    let sampleUID: String
}

/// What an in-process automatic task captured when it started.
struct AutoPlotTaskContext: Equatable, Sendable {
    let rootPath: String
    let sessionID: String
    let presetVersionID: String
    var workflowID: String = AFMAutoPlotPreset.workflowID
}

extension LibraryAssetService {
    // MARK: Receipt + publish

    /// Read-only: the committed publish for `operationID`, if any. Pending/aborted/other kinds are "none".
    func plotPublishReceipt(operationID: String, rootURL: URL) throws -> PlotPublishReceipt? {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager),
              let row = try operation(db, id: operationID), row.type == "plot_publish", row.state == "committed",
              let result = try decodeJSON(PlotOpPayload.self, row.payload).result else { return nil }
        return PlotPublishReceipt(operationID: operationID, result: result)
    }

    /// New-plot publish for an automatic intent. A committed receipt wins before anything is compared
    /// or staged; otherwise the commit guard runs again inside the commit transaction.
    func publishAutoPlot(
        content: StandardizedDatasetContent,
        input: PlotInputRef,
        capturedRootURL: URL,
        rootURL: URL,
        context: AutoPlotTaskContext
    ) throws -> AutoPlotPublishOutcome {
        try publishAutoPlot(
            content: content, inputs: [input],
            operationID: AutoPlotIdentity.operationID(datasetID: input.datasetID, revision: input.revision),
            capturedRootURL: capturedRootURL, rootURL: rootURL, context: context
        )
    }

    /// The same publish for a plot over several inputs, under the identity the caller derived from them.
    func publishAutoPlot(
        content: StandardizedDatasetContent,
        inputs: [PlotInputRef],
        operationID: String,
        capturedRootURL: URL,
        rootURL: URL,
        context: AutoPlotTaskContext
    ) throws -> AutoPlotPublishOutcome {
        let outcome = try publishPlotCore(
            content: content, inputs: inputs, operationID: operationID, capturedRootURL: capturedRootURL,
            rootURL: rootURL, onExistingCommit: .returnReceipt, commitGuard: autoPlotGuard(context)
        )
        return outcome.alreadyCommitted ? .alreadyPublished : .published(outcome.result)
    }

    // MARK: Recovery query

    /// Unfinished intents for the applied preset version. The authority is the coordinator's follow-up
    /// row bound to one specific *standardize operation*: only a committed, successful receipt of that
    /// operation counts, its Datasets must still be ready at the receipted revision with an active
    /// Source owner, and no committed publish receipt may exist. A refused standardization closes the
    /// follow-up; an uncommitted one stays pending for the retry. The Source's latest outcome is never
    /// consulted, so another standardization round cannot be mistaken for this intent.
    func pendingAutoPlotIntents(presetVersionID: String, format: String, rootURL: URL) throws -> [PendingAutoPlotIntent] {
        try requireV2(rootURL)
        if (try? requireWritable(rootURL)) != nil { try? settleFollowups(rootURL: rootURL) }
        let rows: [SQLRow]
        do {
            Self.commitLock.lock()
            defer { Self.commitLock.unlock() }
            guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
                return []
            }
            rows = try db.query(
                """
                SELECT d.asset_id AS dataset_id, d.current_revision AS revision, l.sample_uid AS sample_uid
                FROM coordinator_followup f
                CROSS JOIN asset_operations o ON o.operation_id = f.standardize_operation_id
                    AND o.op_type = 'standardize' AND o.state = 'committed'
                CROSS JOIN json_each(o.payload_json, '$.result.standardized.datasetIDs') j
                CROSS JOIN assets d ON d.asset_id = j.value AND d.kind = 'dataset' AND d.status = 'ready' AND d.format = ?
                CROSS JOIN asset_dependencies dep ON dep.consumer_asset_id = d.asset_id AND dep.dependency_kind = 'dataset_source'
                CROSS JOIN sample_asset_links l ON l.asset_id = dep.upstream_asset_id AND l.ownership_status = 'active'
                WHERE f.kind = 'auto_plot' AND f.state = 'pending'
                  AND json_extract(f.request_json, '$.workflowID') IS NULL
                  AND json_extract(f.request_json, '$.presetVersionID') = ?
                  AND d.current_revision = json_extract(o.payload_json, '$.result.standardized.datasetRevision')
                  AND NOT EXISTS (
                      SELECT 1 FROM asset_operations r
                      WHERE r.op_type = 'plot_publish' AND r.state = 'committed'
                        AND r.operation_id = ? || d.asset_id || '-r' || d.current_revision
                  )
                ORDER BY o.created_at, d.asset_id;
                """,
                [.text(format), .text(presetVersionID), .text(AutoPlotIdentity.operationPrefix)]
            )
        }
        var active: [String: Bool] = [:]
        var pending: [PendingAutoPlotIntent] = []
        for row in rows {
            guard let datasetID = row.string("dataset_id"), let uid = row.string("sample_uid") else { continue }
            let isActive: Bool
            if let cached = active[uid] { isActive = cached } else {
                isActive = activeSample(uid, rootURL: rootURL) != nil
                active[uid] = isActive
            }
            guard isActive else { continue }
            pending.append(PendingAutoPlotIntent(
                datasetID: datasetID, revision: Int(row.int("revision") ?? 1), sampleUID: uid, presetVersionID: presetVersionID
            ))
        }
        return pending
    }
}

extension LibraryAssetService {
    /// Unfinished follow-ups of a workflow that plots per Sample, for the applied preset version: the
    /// standardization committed successfully and the Source still belongs to an active Sample. They stay
    /// pending until the workflow's run over that Sample finished (`closeAutoPlotFollowups`).
    func pendingAutoPlotFollowups(workflowID: String, presetVersionID: String, rootURL: URL) throws -> [PendingAutoPlotFollowup] {
        try requireV2(rootURL)
        if (try? requireWritable(rootURL)) != nil { try? settleFollowups(rootURL: rootURL) }
        let rows: [SQLRow]
        do {
            Self.commitLock.lock()
            defer { Self.commitLock.unlock() }
            guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
                return []
            }
            rows = try db.query(
                """
                SELECT DISTINCT f.standardize_operation_id AS op, l.sample_uid AS sample_uid
                FROM coordinator_followup f
                CROSS JOIN asset_operations o ON o.operation_id = f.standardize_operation_id
                    AND o.op_type = 'standardize' AND o.state = 'committed'
                    AND json_extract(o.payload_json, '$.result.standardized') IS NOT NULL
                CROSS JOIN sample_asset_links l ON l.asset_id = f.source_id AND l.ownership_status = 'active'
                WHERE f.kind = 'auto_plot' AND f.state = 'pending'
                  AND json_extract(f.request_json, '$.workflowID') = ?
                  AND json_extract(f.request_json, '$.presetVersionID') = ?
                ORDER BY o.created_at, f.standardize_operation_id;
                """,
                [.text(workflowID), .text(presetVersionID)]
            )
        }
        var active: [String: Bool] = [:]
        return rows.compactMap { row in
            guard let op = row.string("op"), let uid = row.string("sample_uid") else { return nil }
            if active[uid] == nil { active[uid] = activeSample(uid, rootURL: rootURL) != nil }
            return active[uid] == true ? PendingAutoPlotFollowup(standardizeOperationID: op, sampleUID: uid) : nil
        }
    }

    /// Marks follow-ups finished once their workflow's run over the Sample reached a final result. Safe to repeat.
    func closeAutoPlotFollowups(standardizeOperationIDs: [String], rootURL: URL) throws {
        guard !standardizeOperationIDs.isEmpty else { return }
        try requireV2(rootURL)
        try requireWritable(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager) else {
            return
        }
        try db.transaction {
            for id in standardizeOperationIDs {
                try db.execute(
                    "UPDATE coordinator_followup SET state = 'done' WHERE standardize_operation_id = ? AND kind = 'auto_plot' AND state = 'pending';",
                    [.text(id)]
                )
            }
        }
    }
}
