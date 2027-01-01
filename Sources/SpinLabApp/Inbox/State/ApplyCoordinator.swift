import Foundation
import SpinLabCore
import SpinLabDomain

enum InboxApplyOutcome: Equatable {
    case nothingToApply
    case success(appliedIDs: [UUID], addedDevices: [String] = [])
    case partialSuccess(appliedIDs: [UUID], failedIDs: [UUID], addedDevices: [String] = [])
    case failure(message: String)

    var appliedIDs: [UUID] {
        switch self {
        case .nothingToApply, .failure:
            return []
        case let .success(appliedIDs, _), let .partialSuccess(appliedIDs, _, _):
            return appliedIDs
        }
    }

    var addedDevices: [String] {
        switch self {
        case .nothingToApply, .failure:
            return []
        case let .success(_, addedDevices), let .partialSuccess(_, _, addedDevices):
            return addedDevices
        }
    }
}

struct ApplyCoordinator {
    struct ApplyContext {
        let pendingImports: [SpinLabDomain.PendingImport]
        let routingSnapshots: [UUID: SpinLabDomain.PendingRoutingSnapshot]
        let libraryIndex: LibraryIndex
        let libraryRootURL: URL
    }

    enum ApplyScope {
        case selected(UUID?)
        case all
    }

    struct ApplyProgressUpdate: Sendable {
        let totalCount: Int
        let processedCount: Int
        let appliedCount: Int
        let failedCount: Int
        let currentFileName: String
    }

    func resolveContext(
        libraryRootURL: URL,
        pendingImports: [SpinLabDomain.PendingImport],
        routingSnapshotFor: (SpinLabDomain.PendingImport) -> SpinLabDomain.PendingRoutingSnapshot,
        libraryStore: LibraryStore
    ) -> ApplyContext {
        let routingSnapshots = Dictionary(uniqueKeysWithValues: pendingImports.map { pending in
            (pending.id, routingSnapshotFor(pending))
        })
        let libraryIndex =
            libraryStore.loadIndex(from: libraryRootURL)
            ?? libraryStore.snapshotIndexFromFilesystem(rootURL: libraryRootURL)
        return ApplyContext(
            pendingImports: pendingImports,
            routingSnapshots: routingSnapshots,
            libraryIndex: libraryIndex,
            libraryRootURL: libraryRootURL
        )
    }

    func apply(
        scope: ApplyScope,
        context: ApplyContext,
        libraryStore: LibraryStore,
        applyService: InboxArchiveApplyService,
        draftFor: (UUID) -> PendingImportConfirmationDraft? = { _ in nil },
        routingDrafts: [UUID: PendingRoutingDraft] = [:],
        workflowDefinitions: [WorkflowDefinition] = [],
        archiveRoots: [String: URL] = [:],
        onProgress: ((ApplyProgressUpdate) -> Void)? = nil,
        onAutoPlotTriggers: (([AutoPlotTrigger]) -> Void)? = nil,
        onV2TargetResults: ((UUID, [V2TargetApplyResult]) -> Void)? = nil
    ) async -> InboxApplyOutcome {
        do {
            try InboxArchiveApplyService.requireApplyRoot(context.libraryRootURL)
        } catch {
            return .failure(message: error.localizedDescription)
        }
        let matched = matchedPending(scope: scope, context: context, draftFor: draftFor)
        guard !matched.isEmpty else {
            return .nothingToApply
        }

        var appliedIDs: [UUID] = []
        var failedIDs: [UUID] = []
        var addedDevices: [String] = []
        var lastErrorMessage: String?
        appliedIDs.reserveCapacity(matched.count)
        failedIDs.reserveCapacity(matched.count)

        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        let preview = InboxAgentPreviewService(importPipeline: pipeline, draftBuilder: InboxConfirmationDraftBuilder(
            metadataExtension: pipeline.metadataExtension, workflowDefinitions: workflowDefinitions), libraryStore: libraryStore)
        let applier = InboxAgentApplyService(previewService: preview, workflowDefinitions: workflowDefinitions, applyService: applyService)
        for pending in matched {
            let targets = context.routingSnapshots[pending.id]?.routePlan.targets ?? []
            let draft = draftFor(pending.id)
            // Apply is where the user confirms the draft: record what was confirmed before anything is written.
            applyService.draftAudit.record(
                .confirm, pending: pending, draft: draft, routingDraft: routingDrafts[pending.id],
                targets: InboxDraftAuditRecorder.targets(draft: draft, routeTargets: targets),
                libraryRootURL: context.libraryRootURL
            )

            do {
                guard let draft else { throw AppError.validation("Confirm the import first.") }
                let archived: SpinLabDomain.PendingImport
                do {
                    archived = try applier.archiveConfirmed(pending, draft: draft, libraryRoot: context.libraryRootURL, roots: archiveRoots)
                } catch {
                    applyService.writeAuditEvent(pending: pending, sourceURL: URL(fileURLWithPath: pending.sourceFilePath),
                        targetDrawers: draft.v2Targets.map(\.sampleUID), result: "failed", metadata: ["step": "archive"],
                        libraryRootURL: context.libraryRootURL)
                    throw error
                }
                let applyResult = try applyService.apply(
                    pending: archived,
                    libraryStore: libraryStore,
                    libraryRootURL: context.libraryRootURL,
                    draft: draft,
                    workflowDefinitions: workflowDefinitions
                )
                if !applyResult.autoPlotTriggers.isEmpty { onAutoPlotTriggers?(applyResult.autoPlotTriggers) }
                if !applyResult.v2TargetResults.isEmpty { onV2TargetResults?(pending.id, applyResult.v2TargetResults) }
                for device in applyResult.addedDevices where !addedDevices.contains(device) {
                    addedDevices.append(device)
                }
                if applyResult.isIncompleteV2 {
                    // Not dequeued: only the unfinished stages of the unfinished targets will run again.
                    failedIDs.append(pending.id)
                    lastErrorMessage = applyResult.incompleteSummary
                } else {
                    try? applier.releaseArchiveClaim(for: archived, libraryRoot: context.libraryRootURL)
                    appliedIDs.append(pending.id)
                }
            } catch {
                failedIDs.append(pending.id)
                lastErrorMessage = error.localizedDescription
            }

            onProgress?(
                .init(
                    totalCount: matched.count,
                    processedCount: appliedIDs.count + failedIDs.count,
                    appliedCount: appliedIDs.count,
                    failedCount: failedIDs.count,
                    currentFileName: pending.fileName
                )
            )
            await Task.yield()
        }

        if !appliedIDs.isEmpty && failedIDs.isEmpty {
            return .success(appliedIDs: appliedIDs, addedDevices: addedDevices)
        }
        if !appliedIDs.isEmpty && !failedIDs.isEmpty {
            return .partialSuccess(appliedIDs: appliedIDs, failedIDs: failedIDs, addedDevices: addedDevices)
        }
        return .failure(message: lastErrorMessage ?? "No matched pending imports could be applied.")
    }

    private func matchedPending(
        scope: ApplyScope,
        context: ApplyContext,
        draftFor: (UUID) -> PendingImportConfirmationDraft?
    ) -> [SpinLabDomain.PendingImport] {
        func isEligible(_ pending: SpinLabDomain.PendingImport) -> Bool {
            return InboxArchiveApplyService.canApplyV2(draft: draftFor(pending.id)) { uid in
                context.libraryIndex.samples.contains { sample in
                    !sample.isTrashed && (sample.sampleUID ?? sample.id) == uid
                }
            }
        }

        switch scope {
        case let .selected(pendingID):
            guard let pendingID,
                  let pending = context.pendingImports.first(where: { $0.id == pendingID }),
                  isEligible(pending) else {
                return []
            }
            return [pending]
        case .all:
            return context.pendingImports.filter(isEligible)
        }
    }
}
