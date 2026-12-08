import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("V3.2.2 Atomic Write-Path Smoke")
struct V322AtomicWritePathSmokeTests {

    @Test("atomic write creates parent directories when they do not exist")
    func atomicWriteCreatesParentDirectories() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-v322-smoke-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        // Note: tmpDir itself is NOT created — AtomicFileWriter should create it

        let payload = WorkbenchPlotPayload(
            workflowID: "AHE",
            workflowDisplayName: "AHE",
            title: "Dir Creation Test",
            axisMapping: WorkbenchAxisMapping(xField: "X", yField: "Y"),
            series: [WorkbenchPlotSeries(label: "S", x: [0.0, 1.0], y: [0.0, 1.0])]
        )

        let pngData = try WorkbenchChartRenderer().renderPNG(payload: payload)
        #expect(!pngData.isEmpty)
        let destURL = tmpDir.appending(path: "subdir/output.png")
        try AtomicFileWriter().write(pngData, to: destURL)

        #expect(FileManager.default.fileExists(atPath: destURL.path))
        #expect(try Data(contentsOf: destURL) == pngData)
    }

    @Test("atomic overwrite replaces existing file")
    func atomicWriteOverwritesExistingFile() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-v322-smoke-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let destURL = tmpDir.appending(path: "overwrite.png")
        let initialData = Data("placeholder".utf8)
        try initialData.write(to: destURL)

        let payload = WorkbenchPlotPayload(
            workflowID: "AHE",
            workflowDisplayName: "AHE",
            title: "Overwrite",
            axisMapping: WorkbenchAxisMapping(xField: "X", yField: "Y"),
            series: [WorkbenchPlotSeries(label: "S", x: [0.0, 1.0], y: [0.0, 1.0])]
        )
        let pngData = try WorkbenchChartRenderer().renderPNG(payload: payload)
        try AtomicFileWriter().write(pngData, to: destURL)

        let written = try Data(contentsOf: destURL)
        #expect(written == pngData)
        #expect(written != initialData)
    }
}
