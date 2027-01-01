import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

@Suite("V3.4.1 Manual Override Capture")
struct V341ManualOverrideCaptureTests {

    @Test("pendingMetricOverride is cleared by clearPlot")
    @MainActor
    func overrideClearedByClearPlot() {
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.pendingMetricOverride = WorkbenchMetricOverrideCandidate(
            proposedValue: 0.05, reason: "test"
        )
        #expect(store.pendingMetricOverride != nil)
        store.clearPlot()
        #expect(store.pendingMetricOverride == nil)
    }

}
