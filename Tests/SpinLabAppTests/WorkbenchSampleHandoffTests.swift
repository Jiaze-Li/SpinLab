import Foundation
import Testing
import SpinLabDomain
@testable import SpinLabApp

/// Measurements overview handoff: which Datasets a sample cell opens. Synthetic entries only.
@Suite("Workbench sample handoff")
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
}
