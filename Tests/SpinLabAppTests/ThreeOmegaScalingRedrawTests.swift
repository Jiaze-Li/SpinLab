import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// A redraw is display-only: it must neither cancel nor outlive-and-replace an in-flight Scaling
/// calculation. Each redraw below is issued in the same MainActor turn as the calculation start,
/// so the calculation is guaranteed to still be in flight.
@Suite("3ω Scaling redraw while calculating")
struct ThreeOmegaScalingRedrawTests {

    @MainActor
    private func makeStore() -> ThreeOmegaWorkspaceStore {
        func sweep(_ temperature: Double) -> ThreeOmegaFieldSweepResult {
            ThreeOmegaFieldSweepResult(
                temperatureK: temperature, device: "0deg", hField: [], r1omega: [], r3omega: [],
                iRms: 1e-3, v3omegaWindow: temperature * 1e-7)
        }
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.ingestionResult = ThreeOmegaIngestionResult(
            fieldSweeps: [sweep(10), sweep(20)],
            rtResult: ThreeOmegaRTResult(device: "0deg", temperatureK: [10, 20], rxx: [100, 110]),
            device: "0deg")
        store.geometry = ThreeOmegaGeometry(lxx: 10, lxy: 5, dNm: 20)
        store.v3Method = .window
        store.tabs.activeTab = .scaling
        return store
    }

    @MainActor
    private func settle(_ store: ThreeOmegaWorkspaceStore) async {
        _ = await MainActorPolling.wait(polls: 400, interval: .milliseconds(25)) {
            !store.isRefreshingTransportDerivedPlots
        }
    }

    @MainActor
    private func scalingImage(_ store: ThreeOmegaWorkspaceStore) -> Data? {
        store.tabs.output(for: .scaling).imageData
    }

    @MainActor
    @Test("a redraw does not strand the first calculation")
    func firstCalculationSurvivesRedraw() async {
        let store = makeStore()
        store.refreshTransportDerivedPlots(reason: "test")
        store.rerenderForStyleChange()
        #expect(store.transportDerivedStatus == .refreshing)

        await settle(store)

        #expect(store.transportDerivedStatus == .ready)
        #expect(store.scalingResult?.points.count == 2)
        #expect(scalingImage(store) != nil)
    }

    @MainActor
    @Test("a redraw during a recalculation never presents the previous result as ready")
    func redrawDoesNotRevivePreviousResult() async {
        let store = makeStore()
        store.refreshTransportDerivedPlots(reason: "test")
        await settle(store)
        let previous = store.scalingResult

        store.geometry.dNm = 40
        store.refreshTransportDerivedPlots(reason: "geometry changed")
        store.rerenderForStyleChange()
        #expect(store.transportDerivedStatus == .refreshing)

        await settle(store)

        #expect(store.transportDerivedStatus == .ready)
        #expect(store.scalingResult?.points.first?.scalingY != previous?.points.first?.scalingY)
    }

    @MainActor
    @Test("the calculation draws with the style chosen while it ran")
    func redrawStyleReachesTheResult() async {
        let store = makeStore()
        store.refreshTransportDerivedPlots(reason: "test")
        await settle(store)
        let before = scalingImage(store)

        store.refreshTransportDerivedPlots(reason: "test")
        store.tabs.showPlotGrid.toggle()
        store.rerenderForStyleChange()
        await settle(store)

        #expect(scalingImage(store) != nil)
        #expect(scalingImage(store) != before)
    }

    @MainActor
    @Test("redraws that never pause cannot hold back the result")
    func continuousRedrawsDoNotStarveTheCalculation() async {
        let store = makeStore()
        store.refreshTransportDerivedPlots(reason: "test")

        // As a control being dragged does: every poll issues a redraw, far faster than a draw
        // completes. Counted polls rather than a deadline, so a busy test run cannot expire it.
        _ = await MainActorPolling.wait(polls: 5_000, interval: .milliseconds(1)) {
            guard store.isRefreshingTransportDerivedPlots else { return true }
            store.rerenderForStyleChange()
            return false
        }

        #expect(store.transportDerivedStatus == .ready)
        #expect(scalingImage(store) != nil)
    }

    @MainActor
    @Test("redrawing another tab does not drop the new Scaling plot")
    func otherTabRedrawKeepsScalingOutput() async {
        let store = makeStore()
        store.refreshTransportDerivedPlots(reason: "test")
        store.tabs.activeTab = .rtCurve
        store.rerenderForStyleChange()

        await settle(store)

        #expect(store.transportDerivedStatus == .ready)
        #expect(scalingImage(store) != nil)
    }

    @MainActor
    @Test("a changed input still supersedes the calculation in flight")
    func inputChangeSupersedesCalculation() async {
        let store = makeStore()
        store.refreshTransportDerivedPlots(reason: "test")
        store.geometry.dNm = 40
        store.refreshTransportDerivedPlots(reason: "geometry changed")
        await settle(store)
        let latest = store.scalingResult

        let reference = makeStore()
        reference.geometry.dNm = 40
        reference.refreshTransportDerivedPlots(reason: "test")
        await settle(reference)

        #expect(latest?.points.first?.scalingY == reference.scalingResult?.points.first?.scalingY)

        store.refreshTransportDerivedPlots(reason: "test")
        store.ingestionResult = nil
        store.refreshTransportDerivedPlots(reason: "cleared")
        await settle(store)
        #expect(store.transportDerivedStatus == .idle)
        #expect(store.scalingResult == nil)
        #expect(scalingImage(store) == nil)
    }
}
