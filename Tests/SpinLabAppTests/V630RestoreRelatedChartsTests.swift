import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Pack restore starts a related-charts refresh for the restored samples (#630).
/// Before #630, RT, IV and AHE (cached-ingestion branch) restored without one, so the
/// related-charts list kept the previous analysis's charts.
@MainActor
@Suite("V6.3.0 Pack restore refreshes related charts")
struct V630RestoreRelatedChartsTests {

    private func makeLibraryRoot() throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("v630-related-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    @Test("RT restoreFromPack starts a related-charts refresh")
    func rtRestoreRefreshesRelatedCharts() throws {
        let root = try makeLibraryRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = RTWorkspaceStore(workflowID: WorkflowKey.rt.rawValue)
        store.lastLibraryRootPath = root
        let config = RTPackConfig(legendAnchor: "top-left")
        let result = RTPackResult()
        let pack = try AnalysisPack(
            label: "RT", workflowID: "rt", filePaths: [], sampleKeys: ["S1"],
            config: config, result: result
        )

        store.restoreFromPack(config: config, result: result, pack: pack,
                              restoreSearchState: { _, _ in }, seedSelection: { _, _ in })

        #expect(store.libraryLink.relatedChartsTask != nil)
    }

    @Test("IV restoreFromPack starts a related-charts refresh")
    func ivRestoreRefreshesRelatedCharts() throws {
        let root = try makeLibraryRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue)
        store.lastLibraryRootPath = root
        let config = IVPackConfig(titleTemplate: "#tab", showPlotGrid: true, legendAnchor: "top-left")
        let result = IVPackResult(ingestionResult: IVIngestionResult())
        let pack = try AnalysisPack(
            label: "IV", workflowID: "iv", filePaths: [], sampleKeys: ["S1"],
            config: config, result: result
        )

        store.restoreFromPack(config: config, result: result, pack: pack,
                              restoreSearchState: { _, _ in }, seedSelection: { _, _ in })

        #expect(store.libraryLink.relatedChartsTask != nil)
    }

    @Test("AHE restoreFromPack with a cached result starts a related-charts refresh")
    func aheRestoreRefreshesRelatedCharts() throws {
        let root = try makeLibraryRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.lastLibraryRootPath = root
        let config = AHEPackConfig(
            titleTemplate: "#tab",
            showPlotGrid: true,
            legendAnchor: "",
            seriesRenderMode: .line,
            chartStyleOverrides: [:]
        )
        let result = AHEPackResult(ingestionResult: AHEIngestionResult(
            defaultAxisMapping: WorkbenchAxisMapping(xField: "H (T)", yField: "R_H (Ω)"),
            series: [],
            sourceFiles: [],
            warnings: []
        ))
        let pack = try AnalysisPack(
            label: "AHE", workflowID: WorkflowKey.ahe.rawValue, filePaths: [], sampleKeys: ["S1"],
            config: config, result: result
        )

        store.restoreFromPack(config: config, result: result, pack: pack,
                              restoreSearchState: { _, _ in }, seedSelection: { _, _ in })

        #expect(store.libraryLink.relatedChartsTask != nil)
    }

    @Test("The shared link finds a saved chart by its input files, and drops it when cleared or without a Library")
    func linkFindsSavedChart() async throws {
        let root = try makeLibraryRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        for folder in ["_spinlab", "charts"] {
            try FileManager.default.createDirectory(
                atPath: "\(root)/samples/S1/\(folder)", withIntermediateDirectories: true)
        }
        func payload(_ files: [String]) -> WorkbenchPlotPayload {
            WorkbenchPlotPayload(
                workflowID: WorkflowKey.iv.rawValue, workflowDisplayName: "IV", title: "Test",
                axisMapping: WorkbenchAxisMapping(xField: "X", yField: "Y"),
                series: files.map { WorkbenchPlotSeries(label: $0, x: [], y: [], sourceRef: $0, metadata: [:]) },
                semanticParams: [:]
            )
        }
        let saved = SaveActiveChartToLibraryUseCase().execute(input: SaveActiveChartInput(
            png: Data([0xFF]), payload: payload(["/a.dat", "/b.dat"]), sampleKeys: ["S1"], libraryRootPath: root))
        guard case .success = saved else {
            Issue.record("The chart was not saved: \(saved)")
            return
        }

        let link = WorkbenchLibraryLink()
        func reload() async {
            link.refreshRelatedCharts(sampleKeys: ["S1"])
            await link.relatedChartsTask?.value
        }
        await reload()
        #expect(link.relatedCharts(for: payload(["/a.dat", "/b.dat"])) == nil)

        link.rootPath = root
        await reload()
        #expect(link.relatedCharts(for: payload(["/b.dat", "/a.dat"]))?.count == 1)
        #expect(link.relatedCharts(for: payload(["/a.dat"])) == nil)
        #expect(link.relatedCharts(for: nil) == nil)

        link.clearRelatedCharts()
        #expect(link.relatedCharts(for: payload(["/a.dat", "/b.dat"])) == nil)

        await reload()
        link.rootPath = root + "-missing"
        await reload()
        #expect(link.relatedChartsGrouped.isEmpty)
    }
}
