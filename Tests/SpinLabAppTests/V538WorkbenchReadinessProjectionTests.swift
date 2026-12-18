import Foundation
import Testing
@testable import SpinLabApp

@Suite("Workbench Readiness Projection")
struct V538WorkbenchReadinessProjectionTests {
    @Test("No gating flags when no workflow signals exist")
    func emptyWhenNoSignalsExist() {
        let projection = WorkbenchReadinessProjection(
            searchResultCount: 0,
            selectedCount: 0,
            isRunning: false
        )

        #expect(projection.hasFoundData == false)
        #expect(projection.hasSelectedData == false)
        #expect(projection.isRunning == false)
    }

    @Test("Found data when search results exist")
    func foundDataWhenSearchResultsExist() {
        let projection = WorkbenchReadinessProjection(
            searchResultCount: 4,
            selectedCount: 0,
            isRunning: false
        )

        #expect(projection.hasFoundData)
        #expect(projection.hasSelectedData == false)
    }

    @Test("Selected data when selected IDs exist")
    func selectedDataWhenSelectionsExist() {
        let projection = WorkbenchReadinessProjection(
            searchResultCount: 4,
            selectedCount: 2,
            isRunning: false
        )

        #expect(projection.hasFoundData)
        #expect(projection.hasSelectedData)
    }

    @Test("Running flag is carried through")
    func runningIsCarried() {
        let projection = WorkbenchReadinessProjection(
            searchResultCount: 4,
            selectedCount: 2,
            isRunning: true
        )

        #expect(projection.isRunning)
    }

    @Test("Negative counts clamp to zero")
    func negativeCountsClamp() {
        let projection = WorkbenchReadinessProjection(
            searchResultCount: -3,
            selectedCount: -1,
            isRunning: false
        )

        #expect(projection.searchResultCount == 0)
        #expect(projection.selectedCount == 0)
        #expect(projection.hasFoundData == false)
        #expect(projection.hasSelectedData == false)
    }
}
