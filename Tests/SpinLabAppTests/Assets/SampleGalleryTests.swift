import Foundation
import Testing
@testable import SpinLabApp

@MainActor
@Suite("Saved plots in the sample gallery", .rulesGlobalState)
struct SampleGalleryTests {
    @Test("Saved plots support search, ordering and multi-sample filtering")
    func formalEntries() {
        var state = SampleGalleryState()
        let plot = FormalPlotSummary(
            plotID: "same", revision: 2, isStale: true, title: "Field sweep", workflowLabel: "3ω",
            savedAt: Date(), inputs: [], sampleUIDs: ["A", "B"], sampleLabels: ["PN501", "PN502"],
            batchLabels: [], fileNames: ["scan.lvm"], channelSummary: "bridge 1"
        )
        let other = FormalPlotSummary(
            plotID: "older", revision: 1, isStale: false, title: "Temperature", workflowLabel: "RT",
            savedAt: .distantPast, inputs: [], sampleUIDs: ["A"], sampleLabels: ["PN501"],
            batchLabels: [], fileNames: [], channelSummary: ""
        )
        func ids() -> [String] { state.sampleEntries(formalPlots: [other, plot]).map(\.id) }
        #expect(ids() == [plot.id, other.id])
        state.sortOrder = .oldestFirst
        #expect(ids() == [other.id, plot.id])
        state.filterOption = .multiSampleOnly
        #expect(ids() == [plot.id])
        state.filterOption = .all
        state.searchText = "PN502 SCAN.lvm"
        #expect(ids() == [plot.id])
        state.searchText = "history"
        #expect(ids().isEmpty)
    }

    @Test("Automatic and manual plots survive a fresh catalog read and remain scoped after a supplementary measurement")
    func researchLibrary() async throws {
        let three = ThreeOmegaAutoPlotTests()
        let f = try three.makeFixture(enabled: ["3w", "RT", "AHE"])
        defer { three.cleanup(f) }
        try three.addDataset(f, device: "0deg", temperature: "10")
        try three.addDataset(f, device: "30deg", temperature: "10")
        let preset = try three.applyPreset(f)
        let runner = three.runner(f)
        runner.enqueue(triggers: [three.trigger(f, version: preset.presetVersionID)], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        let first = try f.service.listPlots(rootURL: f.root)
        #expect(first.count == 3)
        try three.addDataset(f, device: "30deg", temperature: "150")
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.root.path
        let hits = try ThreeOmegaAutoPlotWorkflow.hits(sampleUID: f.uid, rootURL: f.root, service: f.service)
        try await three.analyze(store, hits.filter { ThreeOmegaAutoPlotWorkflow.deviceKey($0) == "30deg" })
        _ = try await three.saveFromWorkbench(f, store, tab: .fieldSweep3omega)

        typealias AHE = WP4AHEClosedLoopTests
        let other = AHE.Env(base: .init(s: f.e.s), lease: f.lease, lockDir: f.lockDir, bookDir: f.e.rules)
        let source = try AHE.storeAHE(other, uid: f.e.s.uidB)
        let hit = try AHE.hit(other, datasetID: #require(source.datasetIDs.first))
        let saved = try AHE.save(other, hits: [hit], title: "AHE field loop")
        let ahe = try AHE().publish(other, saved)

        let library = FormalPlotLibrary(service: f.service)
        let plots = try library.summaries(rootURL: f.root, sampleUID: f.uid)
        #expect(plots.count == 4)
        #expect(Set(first.map(\.id)).isSubset(of: Set(plots.map(\.id))))
        #expect(plots.allSatisfy { !$0.fileNames.isEmpty && $0.inputSet != nil })
        #expect(try library.summaries(rootURL: f.root, sampleUID: f.e.s.uidB).map(\.id) == [ahe.plotID])
        #expect(try library.summaries(rootURL: f.root).count == 5)
        if let path = ProcessInfo.processInfo.environment["SPINLAB_GALLERY_GUI_EXPORT_DIR"] {
            _ = try f.e.s.store.syncIndexFromFilesystem(rootURL: f.root)
            try FileManager.default.copyItem(at: f.root, to: URL(fileURLWithPath: path, isDirectory: true))
        }
    }
}
