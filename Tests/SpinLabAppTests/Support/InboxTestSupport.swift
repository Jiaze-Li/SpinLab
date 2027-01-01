import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

// Read-only conveniences over live Inbox routing that only tests call (dead-code batch 6, #363), and input folders for tests.

extension SpinLabAppState {
    var pendingDrawerMatchByID: [UUID: Bool] {
        Dictionary(uniqueKeysWithValues: inboxFeatureStore.pendingImports.map { pending in
            let presentation = pendingRoutePresentation(for: pending)
            return (pending.id, presentation.isLibraryMatched)
        })
    }

    func pendingRoutePlan(for pending: SpinLabDomain.PendingImport) -> SpinLabDomain.RoutePlan {
        inboxFeatureStore.pendingRoutePlan(for: pending)
    }

    func matchedExistingLibraryDrawer(sampleInput: String) -> String? {
        inboxFeatureStore.inboxRoutingState.matchedExistingLibraryDrawer(sampleInput: sampleInput)
    }

    func cachedPendingRoutingSnapshot(for pendingID: UUID) -> SpinLabDomain.PendingRoutingSnapshot? {
        inboxFeatureStore.cachedPendingRoutingSnapshot(for: pendingID)
    }
}

extension V2TargetApplyResult {
    var isSourceUnavailable: Bool {
        if case .sourceUnavailable = standardize { return true }
        return false
    }
}

/// A new folder for a test's input files. The name reader also reads folder names, so the random part has no digits:
/// a UUID with `-289C-` in it reads as 289 °C (#917).
func makeTestInputFolder(_ prefix: String) throws -> URL {
    let random = String(UUID().uuidString.lowercased().filter { $0 != "-" }.map { $0.isNumber ? "x" : $0 })
    let url = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(random)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}

/// Exercise the relay's final per-file checks without sending synthetic files to the system Trash.
extension InboxAgentApplyService {
    func applyAndTrashInFixture(
        _ plan: InboxAgentPreview, request: InboxAgentPreviewService.Request,
        move: @escaping (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    ) throws -> (InboxAgentApplyResult, InboxAgentApplyResult.Cleanup) {
        let trash = try makeTestInputFolder("spinlab-agent-trash")
        defer { try? FileManager.default.removeItem(at: trash) }
        var applier = self
        applier.trashInputFile = { try move($0, trash.appending(path: UUID().uuidString)) }
        let result = applier.apply(.init(preview: request, confirmedPlan: plan))
        let cleanup = applier.trashVerifiedInput(plan, request: request, result: result)
        return (result, cleanup)
    }
}
