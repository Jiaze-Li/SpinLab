// Test-only view of one workflow's search shell state in a single value. The app reads the fields it
// shows one by one from `WorkbenchFeatureStore` (unused-code rule 6a: code only tests call is not
// product code).
import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

struct WorkbenchSearchSnapshot: Sendable {
    let queryText: String
    let results: [WorkflowMeasurementSearchHit]
    let isRunning: Bool
    let message: String?
}

extension WorkbenchFeatureStore {
    func searchSnapshot(for wf: String) -> WorkbenchSearchSnapshot {
        WorkbenchSearchSnapshot(
            queryText: searchQueryText(for: wf),
            results: searchResultsList(for: wf),
            isRunning: isSearchRunning(for: wf),
            message: searchMessage(for: wf)
        )
    }
}
