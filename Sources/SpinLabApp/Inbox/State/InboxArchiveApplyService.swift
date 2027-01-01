import Foundation
import SpinLabCore
import SpinLabDomain

/// Stage-by-stage outcome of one V2 target (WP1 §3.2 ④). The three statements stay separate:
/// "the original file is stored" is not "a Dataset exists" is not "it can be analysed".
struct V2TargetApplyResult: Equatable {
    enum Ingest: Equatable {
        case applied(sourceID: String)
        case failed(String)
    }
    enum Standardize: Equatable {
        case standardized
        case notStandardized(code: String)
        /// A technical problem; the Source is safe and only this step is retried.
        case pending(String)
        /// The stored copy is missing or failed verification. Retrying cannot help; the user may move the
        /// entry out of the queue (the Source stays and the Library shows it as unavailable).
        case sourceUnavailable(String)
        /// The stored file was meanwhile handled differently. Retrying cannot help; the Dataset in the
        /// Library is kept and the user may move the entry out of the queue.
        case conflict(String)
        /// Not reached because the original file was not stored.
        case notReached
    }
    enum Plot: Equatable {
        case none
        case queued
    }

    var sampleUID: String
    var ingest: Ingest
    var standardize: Standardize
    var plot: Plot = .none
    /// Said when this task was answered with a receipt a later correction has replaced.
    var notice: String? = nil
    var noticeTitle = "Dataset Already Corrected"
    /// Devices newly added to the Sample's device table during this apply (#407).
    var addedDevices: [String] = []

    /// Ingest stored and standardization reached a final answer.
    var isFinished: Bool {
        guard case .applied = ingest else { return false }
        switch standardize {
        case .standardized, .notStandardized: return true
        case .pending, .sourceUnavailable, .conflict, .notReached: return false
        }
    }

    var sourceID: String? {
        if case let .applied(id) = ingest { return id }
        return nil
    }

    var problem: String? {
        if case let .failed(message) = ingest { return message }
        if case let .pending(message) = standardize { return message }
        if case let .sourceUnavailable(message) = standardize { return "Source unavailable: \(message)" }
        if case let .conflict(message) = standardize { return message }
        return nil
    }
}

struct InboxArchiveApplyResult: Equatable {
    var autoPlotTriggers: [AutoPlotTrigger] = []
    /// Per-target stages of a V2 apply.
    var v2TargetResults: [V2TargetApplyResult] = []
    /// Devices newly added to Sample device tables during this apply (#407).
    var addedDevices: [String] = []

    /// V2: some target is not finished. The entry stays in the queue; finished stages are not redone.
    var isIncompleteV2: Bool { !v2TargetResults.isEmpty && !v2TargetResults.allSatisfy(\.isFinished) }
    var incompleteSummary: String {
        v2TargetResults.compactMap { $0.problem.map { "\($0)" } }.joined(separator: " · ")
    }
}

struct InboxArchiveApplyService {
    private let auditLogger: any AuditLogging
    /// Tests inject a service bound to their own write lease or fault hook.
    private let makeAssetService: (LibraryStore) -> LibraryAssetService

    init(
        auditLogger: (any AuditLogging)? = nil,
        makeAssetService: ((LibraryStore) -> LibraryAssetService)? = nil
    ) {
        self.auditLogger = auditLogger ?? AuditLogger.shared
        self.makeAssetService = makeAssetService ?? { LibraryAssetService(libraryStore: $0) }
    }

    /// Edit-confirm events go to the same audit log as this service's apply events.
    var draftAudit: InboxDraftAuditRecorder { InboxDraftAuditRecorder(auditLogger: auditLogger) }

    /// The single "can this draft be applied" judgement (replaces three scattered copies).
    /// It does not depend on any adapter or on channels being confirmed: only on valid targets.
    static func canApplyV2(draft: PendingImportConfirmationDraft?, isValidActiveSample: (String) -> Bool) -> Bool {
        guard let targets = draft?.v2Targets, !targets.isEmpty else { return false }
        var seen = Set<String>()
        for target in targets {
            let uid = target.sampleUID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !uid.isEmpty, seen.insert(uid).inserted else { return false }
            // A stored target stays applicable even if its Sample was trashed since: only unfinished ones need a live Sample.
            if !target.isIngested, !isValidActiveSample(uid) { return false }
        }
        return true
    }

    func apply(
        pending: SpinLabDomain.PendingImport,
        libraryStore: LibraryStore,
        libraryRootURL: URL,
        draft: PendingImportConfirmationDraft? = nil,
        workflowDefinitions: [WorkflowDefinition] = []
    ) throws -> InboxArchiveApplyResult {
        try Self.requireApplyRoot(libraryRootURL)
        guard let draft, !draft.v2Targets.isEmpty else {
            throw LibraryAssetError.invalidSample("no target sample selected")
        }
        let workflow = workflowDefinition(for: draft.workflowID, workflowDefinitions: workflowDefinitions)?.id
            ?? draft.workflowID.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let sourceURL = URL(fileURLWithPath: pending.sourceFilePath)
        if draft.v2Targets.contains(where: { $0.ingestedSourceID == nil }),
           let reason = MeasurementCompleteness.importIssue(at: sourceURL, workflowID: workflow) {
            throw AppError.state("\(pending.fileName) — \(reason). Original left in place.")
        }
        let assetService = makeAssetService(libraryStore)
        let context = ingestContext(pending: pending, sourceURL: sourceURL, draft: draft, workflow: workflow)
        let coordinator = V2SourceStandardizationCoordinator(service: assetService, rootURL: libraryRootURL)
        // Read the applied preset once, before any step; unreadable or off means no intent (fail-closed).
        let intent = coordinator.currentAutoPlotIntent(workflowID: workflow)

        var results: [V2TargetApplyResult] = []
        var triggers: [AutoPlotTrigger] = []
        for target in draft.v2Targets {
            let uid = target.sampleUID.trimmingCharacters(in: .whitespacesAndNewlines)
            var result = V2TargetApplyResult(sampleUID: uid, ingest: .failed(""), standardize: .notReached)
            let channelsForTarget = effectiveChannels(of: target, pending: pending, workflow: workflow)

            // ① Ingest. A target that is already stored is never re-sent: later edits to workflow or
            // conditions cannot change a committed Source, so they must not turn into a request mismatch.
            let sourceID: String
            if let stored = target.ingestedSourceID {
                sourceID = stored
                result.ingest = .applied(sourceID: stored)
            } else {
                do {
                    let receipt = try assetService.ingestSource(
                        SourceIngestRequest(
                            sourceFileURL: sourceURL, targetSampleUID: uid, operationID: target.ingestOperationID,
                            context: context,
                            effectiveChannels: channelsForTarget,
                            reuseSourceID: target.reuseSourceID
                        ),
                        rootURL: libraryRootURL
                    )
                    sourceID = receipt.sourceID
                    result.ingest = .applied(sourceID: receipt.sourceID)
                    let deviceCandidates = [context.conditions[BuiltInConditionID.device]?.value].compactMap { $0 }
                        + (channelsForTarget ?? []).compactMap(\.device)
                    let deviceSync = InboxDeviceTableSyncService().autoAddNewDevicesIfNeeded(
                        deviceNames: deviceCandidates,
                        sampleUID: uid,
                        libraryStore: libraryStore,
                        libraryRootURL: libraryRootURL
                    )
                    result.addedDevices = deviceSync.added
                    if let warning = deviceSync.warning {
                        result.noticeTitle = "Check Sample Device Table"
                        result.notice = warning
                    }
                    var ingestMeta: [String: String] = [
                        "stage": "ingest",
                        "sourceID": receipt.sourceID,
                        "reusedSource": "\(receipt.reusedSource)",
                        "sampleUID": uid
                    ]
                    if !deviceSync.added.isEmpty {
                        ingestMeta["addedDevices"] = deviceSync.added.joined(separator: ", ")
                    }
                    if let warning = deviceSync.warning {
                        ingestMeta["deviceSyncWarning"] = warning
                    }
                    writeAuditEvent(
                        pending: pending, sourceURL: sourceURL, targetDrawers: [uid], result: "applied",
                        metadata: ingestMeta,
                        libraryRootURL: libraryRootURL
                    )
                } catch {
                    result.ingest = .failed(error.localizedDescription)
                    writeAuditEvent(
                        pending: pending, sourceURL: sourceURL, targetDrawers: [uid], result: "failed",
                        metadata: ["stage": "ingest", "reason": error.localizedDescription], libraryRootURL: libraryRootURL
                    )
                    results.append(result)
                    continue
                }
            }

            // ② Standardize from the stored copy (adapter by container format) and ③ the AFM follow-up.
            let standardizeOp = LibraryAssetService.standardizeOperationID(forIngest: target.ingestOperationID)
            // The stored context is the truth for a committed Source; the draft only speaks for a new one.
            let confirmedWorkflow: String?
            if let stored = try? assetService.sourceContext(sourceID: sourceID, rootURL: libraryRootURL) {
                confirmedWorkflow = stored.workflowOrigin.isConfirmed ? stored.workflowID : nil
            } else {
                confirmedWorkflow = context.workflowOrigin.isConfirmed ? context.workflowID : nil
            }
            do {
                let outcome = try coordinator.standardize(
                    sourceID: sourceID, sampleUID: uid, operationID: standardizeOp, fileName: sourceURL.lastPathComponent,
                    confirmedWorkflowID: confirmedWorkflow, autoPlotIntent: intent
                )
                switch outcome.result {
                case .standardized:
                    result.standardize = .standardized
                    let summaries = try? assetService.sourceStatusSummaries(forSampleUID: uid, rootURL: libraryRootURL)
                    if let notice = summaries?.first(where: { $0.sourceID == sourceID })?.notice {
                        result.noticeTitle = "Check This File"
                        result.notice = "\(sourceURL.lastPathComponent): \(notice)."
                    }
                case let .notStandardized(code, detail):
                    result.standardize = .notStandardized(code: code)
                    // A refused mapping must not look like a finished import.
                    if StandardizationRefusalText.isMappingRefusal(code) {
                        result.noticeTitle = "File Saved, No Dataset Made"
                        result.notice = "\(sourceURL.lastPathComponent) was saved to the Library, but no dataset was made "
                            + "(\(StandardizationRefusalText.reason(code))): \(detail). "
                            + "\(StandardizationRefusalText.nextStep(code) ?? "") You find it under the Sample in the Library."
                    }
                }
                if let trigger = outcome.autoPlotTrigger {
                    triggers.append(trigger)
                    result.plot = .queued
                }
                writeAuditEvent(
                    pending: pending, sourceURL: sourceURL, targetDrawers: [uid], result: "applied",
                    metadata: ["stage": "standardize", "sourceID": sourceID, "outcome": "\(outcome.result)"],
                    libraryRootURL: libraryRootURL
                )
                if let revision = try? assetService.supersedingRevision(standardizeOperationID: standardizeOp, rootURL: libraryRootURL) {
                    result.notice = "This file was already stored, and its dataset was later corrected (now revision \(revision)). The corrected dataset is kept."
                }
            } catch let LibraryAssetError.sourceUnavailable(reason) {
                result.standardize = .sourceUnavailable(reason)
                writeAuditEvent(
                    pending: pending, sourceURL: sourceURL, targetDrawers: [uid], result: "failed",
                    metadata: ["stage": "standardize", "sourceID": sourceID, "reason": "source unavailable: \(reason)"],
                    libraryRootURL: libraryRootURL
                )
            } catch let error as LibraryAssetError where error.isPermanentStandardizationConflict {
                result.standardize = .conflict(error.localizedDescription)
                writeAuditEvent(
                    pending: pending, sourceURL: sourceURL, targetDrawers: [uid], result: "failed",
                    metadata: ["stage": "standardize", "sourceID": sourceID, "reason": error.localizedDescription],
                    libraryRootURL: libraryRootURL
                )
            } catch {
                result.standardize = .pending(error.localizedDescription)
                writeAuditEvent(
                    pending: pending, sourceURL: sourceURL, targetDrawers: [uid], result: "failed",
                    metadata: ["stage": "standardize", "sourceID": sourceID, "reason": error.localizedDescription],
                    libraryRootURL: libraryRootURL
                )
            }
            results.append(result)
        }
        var orderedAddedDevices: [String] = []
        for d in results.flatMap(\.addedDevices) where !orderedAddedDevices.contains(d) {
            orderedAddedDevices.append(d)
        }
        return InboxArchiveApplyResult(
            autoPlotTriggers: triggers,
            v2TargetResults: results,
            addedDevices: orderedAddedDevices
        )
    }

    static func requireApplyRoot(_ root: URL) throws {
        try LibraryLayoutRouter.requireSupportedRoot(root)
        if let reason = LibraryOpenGuard.blockReason(rootURL: root) {
            throw AppError.state(reason)
        }
    }

    func writeAuditEvent(
        pending: SpinLabDomain.PendingImport,
        sourceURL: URL,
        targetDrawers: [String],
        result: String,
        metadata: [String: String],
        libraryRootURL: URL
    ) {
        let event = AuditEvent(
            eventID: UUID().uuidString,
            timestamp: InboxDraftAuditRecorder.timestampFormatter.string(from: Date()),
            action: "apply_import",
            sourceFileName: pending.fileName,
            sourceFilePath: sourceURL.path,
            targetDrawers: targetDrawers,
            result: result,
            metadata: metadata
        )
        auditLogger.logImportEvent(event, libraryRootURL: libraryRootURL)
    }

    private func workflowDefinition(
        for workflowID: String,
        workflowDefinitions: [WorkflowDefinition]
    ) -> WorkflowDefinition? {
        let normalized = workflowID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        return workflowDefinitions.first {
            $0.id.caseInsensitiveCompare(normalized) == .orderedSame
        }
    }
}

private extension InboxArchiveApplyService {
    /// The target's confirmed channels. An RT or MR file with several channels of one Sample also records each
    /// channel's device (specs/03 K7); a single channel keeps using the file's Device condition.
    func effectiveChannels(
        of target: V2IngestTarget, pending: SpinLabDomain.PendingImport, workflow: String?
    ) -> [EffectiveChannel]? {
        guard let ids = target.effectiveChannelIDs else { return nil }
        let perChannel = ids.count > 1 && (WorkflowKey.rt.matches(workflow) || WorkflowKey.mr.matches(workflow))
        return ids.map { id in
            let device = perChannel ? target.channelDevice(id, hints: pending.parsedHints.channelHints) : ""
            return EffectiveChannel(id: id, device: device.isEmpty ? nil : device)
        }
    }

    /// Context captured for ingest: values equal to what the file name rules proposed are `rule`,
    /// anything the user typed or changed is `manual`; unresolved stays unknown.
    func ingestContext(
        pending: SpinLabDomain.PendingImport, sourceURL: URL, draft: PendingImportConfirmationDraft, workflow: String?
    ) -> SourceContextInput {
        let hints = pending.parsedHints
        var conditions: [String: ContextConditionValue] = [:]
        for (key, raw) in draft.conditionValues.sorted(by: { $0.key < $1.key }) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            let isRule = hints.conditionValues[key] == value
            if isRule, let typed = hints.typedConditions[key] {
                conditions[key] = ContextConditionValue(value: typed.displayText, origin: .rule)
            } else {
                conditions[key] = ContextConditionValue(value: value, origin: isRule ? .rule : .manual)
            }
        }
        for (key, typed) in hints.typedConditions.sorted(by: { $0.key < $1.key }) where conditions[key] == nil {
            conditions[key] = ContextConditionValue(value: typed.displayText, origin: .rule)
        }
        let timestamp = MeasurementTimestampResolver().resolve(fileURL: sourceURL)
        let measuredOrigin: ContextOrigin
        switch timestamp.provenance {
        case .instrumentHeader, .filename: measuredOrigin = .rule
        case .filesystemFallback: measuredOrigin = .fallback
        case .unknown: measuredOrigin = .unknown
        }
        let workflowOrigin: ContextOrigin = workflow == nil ? .unknown
            : (WorkflowKey.isSame(hints.workflowID, workflow) ? .rule : .manual)
        return SourceContextInput(
            workflowID: workflow, workflowOrigin: workflowOrigin, conditions: conditions,
            measuredAt: timestamp.value.map { ISO8601DateFormatter().string(from: $0) },
            measuredAtOrigin: measuredOrigin,
            interpretation: (timestamp.rawText.map { ["measuredAtText": $0] } ?? [:])
                .merging(draft.originalOnly == true ? StandardizationDisposition.declinedInterpretation : [:]) { $1 },
            legacyPath: pending.originalFilePath ?? pending.sourceFilePath
        )
    }
}

private extension LibraryAssetError {
    /// Refusals of a standardize step that the very same task can never get past.
    var isPermanentStandardizationConflict: Bool {
        switch self {
        case .standardizationSuperseded, .alreadyStandardizedWithDifferentMapping, .operationRequestMismatch: return true
        default: return false
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
