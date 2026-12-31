import Foundation
import SpinLabDomain

extension SpinLabAppState {

    func refreshPendingDrawerMatches(for pendingIDs: [UUID]? = nil) {
        inboxFeatureStore.refreshPendingDrawerMatches(for: pendingIDs)
    }

    func pendingRoutingSnapshot(for pending: SpinLabDomain.PendingImport) -> SpinLabDomain.PendingRoutingSnapshot {
        inboxFeatureStore.pendingRoutingSnapshot(for: pending)
    }
}
