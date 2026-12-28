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
