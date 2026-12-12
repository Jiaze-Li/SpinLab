import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Workbench speed on a Library of the WP9 rehearsal's size (issue #438): RT Analyze of 32 files and an AFM
/// search. The full-size run is repeatable with `SPINLAB_REAL_SIZE_TIMING=1 swift test --filter RealSizeWorkbench`;
/// without it the same flow runs on a one-tenth Library and checks the result, not the clock.
@Suite("Real-size Workbench timing")
@MainActor
struct RealSizeWorkbenchTimingTests {
    private static let isFullRun = ProcessInfo.processInfo.environment["SPINLAB_REAL_SIZE_TIMING"] == "1"

    private func clock<T>(_ label: String, _ body: () async throws -> T) async rethrows -> (value: T, seconds: Double) {
        let start = ContinuousClock.now
        let value = try await body()
        let d = ContinuousClock.now - start
        let seconds = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        print("[RealSizeTiming] \(label): \(String(format: "%.2f", seconds)) s")
        return (value, seconds)
    }

    @Test("RT Analyze of 32 files and AFM search on a real-size Library")
    func timings() async throws {
        let built = try await clock("build Library") {
            try RealSizeLibraryFixture.build(Self.isFullRun ? RealSizeLibraryFixture.full : RealSizeLibraryFixture.full.scaled(by: 10))
        }.value
        defer { P2a.cleanup(built.env) }

        // Search: the whole Library, then the AFM text query the GUI sends.
        let search = SearchWorkflowMeasurementsUseCase()
        let all = await clock("AFM search (all hits)") {
            try! search.execute(query: WorkflowSearchQuery(rawText: ""), libraryRootURL: built.root)
        }
        let afmHits = all.value.filter { $0.workflowID.lowercased() == "afm" }
        #expect(afmHits.count == built.afmDatasetIDs.count)
        // The search is not finished until the per-Sample numeric display of its hits is read (as the Workbench does).
        let display = await clock("AFM numeric display of hits") {
            await SpinLabDataActor().lookupSampleNumericDisplays(libraryRootPath: built.root.path, sampleKeys: Set(afmHits.map(\.sampleKey)).sorted()).count
        }
        let rtHits = all.value.filter { $0.workflowID.lowercased() == "rt" }.sorted { $0.id < $1.id }
        #expect(rtHits.count == built.rtDatasetIDs.count)

        // RT: the first 32 files, analyzed exactly as the Workbench does.
        let selected = Array(rtHits.prefix(32))
        let analysis = await clock("RT analyze 32 files") {
            selected.flatMap {
                AnalyzeRTWorkflowUseCase().executeStandard(
                    hit: $0, workflowID: "rt", resolve: AnalyzeRTWorkflowUseCase.libraryResolver(rootPath: built.root.path)
                )
            }
        }
        #expect(analysis.value.count == selected.count)
        #expect(analysis.value.allSatisfy { !$0.temperatureK.isEmpty && $0.temperatureK.count == $0.rxx.count })

        // A narrowed catalog read answers exactly what the full catalog filtered by the same query answers.
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let fullCatalog = try service.listMeasurementCatalog(rootURL: built.root)
        let probe = try #require(fullCatalog.datasets.first { $0.datasetFormat == AFMDatasetCodec.format })
        let queries = [
            MeasurementCatalogQuery(datasetID: built.rtDatasetIDs[0]),
            MeasurementCatalogQuery(sampleUID: probe.sampleUID),
            MeasurementCatalogQuery(datasetFormat: AFMDatasetCodec.format),
            MeasurementCatalogQuery(sampleUID: probe.sampleUID, datasetFormat: AFMDatasetCodec.format),
            MeasurementCatalogQuery(datasetID: "no-such-dataset"),
        ]
        for query in queries {
            let narrowed = try service.listMeasurementCatalog(query: query, rootURL: built.root)
            #expect(narrowed.datasets == fullCatalog.datasets.filter(query.matches))
            let withoutSourceOnly = try service.listMeasurementCatalog(query: query, includeSourceOnly: false, rootURL: built.root)
            #expect(withoutSourceOnly.datasets == narrowed.datasets && withoutSourceOnly.sourceOnly.isEmpty)
        }

        if Self.isFullRun {
            #expect(analysis.seconds <= 10, "RT 32 files must reach a result within 10 s")
            #expect(all.seconds + display.seconds <= 5, "AFM search must finish within 5 s")
        }
    }
}
