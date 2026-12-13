import Foundation
import Testing
import SpinLabDomain
@testable import SpinLabApp

/// Measurements overview handoff: which Datasets a sample cell opens. Synthetic entries only.
@Suite("Workbench sample handoff")
@MainActor
struct WorkbenchSampleHandoffTests {
    private func entry(_ id: String, sample: String, uid: String, workflow: String?, format: String = MeasurementTableCodec.format) -> MeasurementCatalogEntry {
        MeasurementCatalogEntry(
            datasetID: id, datasetFormat: format, revision: 1, sourceID: "src-\(id)", sampleUID: uid,
            originalFileName: "\(id).dat", workflowID: workflow, workflowOrigin: workflow == nil ? .unknown : .manual,
            conditions: [:], effectiveChannels: [EffectiveChannel(id: "Vxx")], datasetChannelIDs: [],
            measuredAt: nil, measuredAtOrigin: .unknown, sampleDisplayName: sample, batchID: "B1",
            substrate: "", sampleNumericTags: [:], sampleKey: sample
        )
    }

    private let rt = WorkbenchV2InputRegistry.registration(forWorkflowID: WorkflowKey.rt.rawValue)!

    @Test("takes every device Dataset of the sample and workflow, nothing else")
    func picksOneSamplesDatasets() {
        let catalog = MeasurementCatalog(datasets: [
            entry("d1", sample: "S1", uid: "u1", workflow: "rt"),
            entry("d2", sample: "S1", uid: "u1", workflow: "rt"),
            entry("d3", sample: "S1", uid: "u1", workflow: "ahe"),
            entry("d4", sample: "S2", uid: "u2", workflow: "rt"),
            entry("d5", sample: "S1", uid: "u1", workflow: nil),
        ], sourceOnly: [])
        let hits = WorkbenchSampleHandoff.hits(in: catalog, sampleKey: " S1 ", registration: rt, displayName: "RT")
        #expect(hits.compactMap { $0.inputRef?.stableID }.count == 2)
        #expect(Set(hits.map(\.sampleKey)) == ["S1"])
        #expect(Set(hits.map(\.workflowID)) == [rt.workflowID])
    }

    @Test("a sample without data of the workflow gives no hits")
    func emptyWhenNone() {
        let catalog = MeasurementCatalog(datasets: [entry("d1", sample: "S1", uid: "u1", workflow: "ahe")], sourceOnly: [])
        #expect(WorkbenchSampleHandoff.hits(in: catalog, sampleKey: "S1", registration: rt, displayName: "RT").isEmpty)
    }

    private func hits(_ n: Int, workflow: String) -> [WorkflowMeasurementSearchHit] {
        let reg = WorkbenchV2InputRegistry.registration(forWorkflowID: workflow)!
        let catalog = MeasurementCatalog(datasets: (1...n).map { entry("h\($0)", sample: "S1", uid: "u1", workflow: workflow) }, sourceOnly: [])
        return WorkbenchSampleHandoff.hits(in: catalog, sampleKey: "S1", registration: reg, displayName: workflow)
    }

    @Test("single-select workflow with one file selects it and runs once")
    func singleFileRuns() {
        let appState = SpinLabAppState()
        let h = hits(1, workflow: "afm")
        var snapshots: [WorkbenchSelectedHitsSnapshot] = []
        let message = WorkbenchSampleHandoffCoordinator(context: appState).handOff(hits: h, workflowID: "afm", isAnalyzing: false) { snapshots.append($0) }
        #expect(message == nil)
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.selectedIDs == Set(h.map(\.id)))
    }

    @Test("single-select workflow with several files runs nothing and keeps the pick-one message")
    func severalFilesAskToPick() {
        let appState = SpinLabAppState()
        var runs = 0
        let message = WorkbenchSampleHandoffCoordinator(context: appState).handOff(hits: hits(3, workflow: "rsm"), workflowID: "rsm", isAnalyzing: false) { _ in runs += 1 }
        #expect(message == nil)
        #expect(runs == 0)
        #expect(appState.workbench.selectedSearchResultIDs(for: "rsm").isEmpty)
        #expect(appState.workbench.searchMessage(for: "rsm")?.contains("pick one") == true)
    }

    @Test("multi-select workflow selects every device and runs once; a running analysis is reported, not run")
    func multiSelectAndBusy() {
        let appState = SpinLabAppState()
        let h = hits(2, workflow: "rt")
        var runs = 0
        #expect(WorkbenchSampleHandoffCoordinator(context: appState).handOff(hits: h, workflowID: "rt", isAnalyzing: false) { _ in runs += 1 } == nil)
        #expect(runs == 1)
        #expect(appState.workbench.selectedSearchResultIDs(for: "rt") == Set(h.map(\.id)))
        let busy = WorkbenchSampleHandoffCoordinator(context: appState).handOff(hits: h, workflowID: "rt", isAnalyzing: true) { _ in runs += 1 }
        #expect(busy?.contains("already running") == true)
        #expect(runs == 1)
    }

    @Test("handoff only selects and runs: no Plot or Result is written")
    func noSave() {
        let appState = SpinLabAppState()
        let before = appState.workbench.searchMessage(for: "rt")
        _ = WorkbenchSampleHandoffCoordinator(context: appState).handOff(hits: hits(1, workflow: "rt"), workflowID: "rt", isAnalyzing: false) { _ in }
        #expect(before != appState.workbench.searchMessage(for: "rt"))
        #expect(appState.v2LibraryRootURL == nil, "no Library is open, so a save would have nowhere to go")
    }
}
