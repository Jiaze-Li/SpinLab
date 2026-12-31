import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("V3.1.0 Workbench Foundation")
struct V310WorkbenchFoundationTests {
    @Test("schema round-trip for V3.1 contracts")
    func schemaRoundTrip() throws {
        let payload = WorkbenchPlotPayload(
            workflowID: "ahe",
            workflowDisplayName: "AHE",
            title: "AHE PN20 STO001",
            axisMapping: WorkbenchAxisMapping(xField: "field", yField: "rxy"),
            series: [
                WorkbenchPlotSeries(
                    label: "PN20 80K 30deg",
                    x: [0.0, 0.1],
                    y: [1.2, 1.3],
                    sourceRef: "batches/PN20/samples/PN20_STO001/measurements/ahe/a.dat"
                )
            ],
            semanticParams: ["normalization": "none"],
            styleParams: ["grid": "on", "theme": "default"]
        )
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let decodedPayload = try decoder.decode(WorkbenchPlotPayload.self, from: encoder.encode(payload))

        #expect(decodedPayload == payload)
    }

    @Test("chart identity is deterministic and style-independent")
    func chartIdentityDeterministic() {
        let payloadA = WorkbenchPlotPayload(
            workflowID: "ahe",
            workflowDisplayName: "AHE",
            title: "Chart A",
            axisMapping: WorkbenchAxisMapping(xField: "Field", yField: "Rxy"),
            series: [
                WorkbenchPlotSeries(label: "S1", x: [0], y: [1], sourceRef: "Batches\\PN20\\ahe.DAT"),
                WorkbenchPlotSeries(label: "S2", x: [0], y: [1], sourceRef: "batches/pn20/a.dat")
            ],
            semanticParams: ["normalization": "none"],
            styleParams: ["grid": "on"]
        )
        var payloadB = payloadA
        payloadB.styleParams = ["grid": "off"]
        payloadB.title = "Chart B"

        let keyA = WorkbenchChartIdentity.makeSourceIdentityKey(from: payloadA)
        let keyB = WorkbenchChartIdentity.makeSourceIdentityKey(from: payloadB)
        #expect(keyA == keyB)
    }

    @Test("atomic writer commits and overwrites target content")
    func atomicWriterCommitAndOverwrite() throws {
        let fixture = try TempDirFixture()
        defer { fixture.cleanup() }

        let writer = AtomicFileWriter()
        let targetURL = fixture.rootURL.appending(path: "artifacts/output.json")
        try writer.write(Data("v1".utf8), to: targetURL)
        let v1 = try Data(contentsOf: targetURL)
        #expect(String(decoding: v1, as: UTF8.self) == "v1")

        try writer.write(Data("v2".utf8), to: targetURL)
        let v2 = try Data(contentsOf: targetURL)
        #expect(String(decoding: v2, as: UTF8.self) == "v2")
    }
}

private struct TempDirFixture {
    let rootURL: URL
    private let fileManager: FileManager = .default

    init() throws {
        rootURL = fileManager.temporaryDirectory.appending(path: "spinlab-v310-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? fileManager.removeItem(at: rootURL)
    }
}
