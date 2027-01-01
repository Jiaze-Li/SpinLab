import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// #455: the standalone RT computation reads the same curves and gives the same plot data as the
/// use case and renderer calls the page made before.
@Suite("RT plot computation")
struct RTPlotComputationTests {

    private func hit(path: String, conditions: [String: String] = [:]) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            fileHitID: path + ".spinlab.json",
            measurementFilePath: path,
            sourceFilePath: path,
            workflowID: "rt",
            workflowDisplayName: "RT",
            workflowCanonicalID: "rt",
            batchID: "PN120",
            sampleKey: "PN120|a|STO|001",
            sampleSubstrate: "STO001",
            conditions: conditions,
            channels: [],
            appliedAt: .distantPast
        )
    }

    private func writeLVM() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "rtcomp_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "D1_RT.lvm")
        try RTFixtures.lvm().write(to: url)
        return url
    }

    private func result(device: String, path: String, rxx: [Double]) -> RTAnalysisResult {
        RTAnalysisResult(
            workflowID: "rt", sourceFilePath: path, sourceHitID: path + ".spinlab.json", sampleKey: "PN120|a|STO|001",
            format: .lvm, device: device, temperatureK: [10, 150, 300], rxx: rxx
        )
    }

    @Test("saved selections and RT results retain their original identity keys")
    func savedIdentityKeys() throws {
        let selection = hit(path: "/data/D1.lvm")
        let curve = result(device: "D1", path: selection.measurementFilePath, rxx: [1, 2, 3])
        func check<T: Codable & Equatable>(_ value: T) throws {
            let data = try JSONEncoder().encode(value)
            let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(fields["sidecarPath"] as? String == "/data/D1.lvm.spinlab.json")
            #expect(try JSONDecoder().decode(T.self, from: data) == value)
        }
        try check(selection)
        try check(curve)
        #expect(curve.sourceHitID == selection.id)
    }

    @Test("reading files gives the same results as the use case")
    func analyzeParityWithUseCase() throws {
        let url = try writeLVM(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let hits = [hit(path: url.path), hit(path: "/missing/D2_RT.lvm")]
        let numeric = ["PN120|a|STO|001": ["氧压": "1e-3"]]
        let unused: RTPlotComputation.StandardResolver = { _ in throw CocoaError(.fileNoSuchFile) }

        let results = RTPlotComputation.analyze(
            hits: hits, workflowID: "rt", numericDisplayBySample: numeric, resolveStandard: unused
        )
        let useCase = AnalyzeRTWorkflowUseCase()
        let expected = hits.map { useCase.execute(hit: $0, workflowID: "rt", numericDisplay: numeric[$0.sampleKey] ?? [:]) }
        #expect(results == expected)
        #expect(RTPlotComputation.plottable(results).count == 1)
    }

    @Test("the plot data matches the renderer call it replaces")
    func payloadParityWithRenderer() throws {
        let results = [
            result(device: "D1", path: "/data/D1_RT.lvm", rxx: [45, 80, 120]),
            result(device: "D1", path: "/data/D1b_RT.lvm", rxx: []),
        ]
        let plot = RTPlotComputation.PlotInput(
            workflowID: "rt", titleTemplate: "#tab #device #sample", titleTokens: ["sample": "PN120"]
        )
        var renderer = RTPlotRenderer()
        renderer.workflowID = "rt"
        renderer.titleTemplate = "#tab #device #sample"
        renderer.titleTokens = ["sample": "PN120"]
        let expected = try #require(renderer.makePayloads(results: results))

        let payloads = try #require(RTPlotComputation.payloads(results: results, plot: plot))
        #expect(payloads.manifestPayload == expected.manifestPayload)
        #expect(payloads.displayPayload == expected.displayPayload)
        #expect(payloads.manifestPayload.series.count == 1)
        #expect(RTPlotComputation.payloads(results: [results[1]], plot: plot) == nil)
    }

    @Test("title tokens carry the sample, numeric values and test temperature")
    func titleTokens() {
        let path = "/data/D1_RT.lvm"
        let selected = hit(path: path, conditions: ["temperature": "300K"])
        let tokens = RTPlotComputation.titleTokens(
            hit: selected, numericDisplay: ["氧压": "1e-3"],
            conditions: RTPlotComputation.conditions(for: selected, in: [])
        )
        #expect(tokens == ["sample": selected.sampleBatchAndSubstrate, "氧压": "1e-3", "测试温度": "300K"])
    }
}
