import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("V3.2.6 Run Manifest Trace")
struct V326RunManifestTraceTests {

    // MARK: - Manifest provenance fields

    @Test("manifest contains all required provenance fields")
    func manifestContainsRequiredProvenanceFields() throws {
        let fixture = try Fixture326()
        defer { fixture.cleanup() }

        let payload = makePayload(sourceRef: "run1.dat")
        let useCase = fixture.makePersistUseCase()
        let pngData = Data([0x89, 0x50, 0x4E, 0x47])
        let result = try useCase.execute(
            sampleKey: "S1", payload: payload, imageData: pngData,
            runID: "fixed-run-id", generatedAt: .distantPast, appVersion: "v3.2.6"
        )

        let manifest = try fixture.loadManifest(at: result.manifestPath)
        #expect(!manifest.runID.isEmpty)
        #expect(!manifest.manifestID.isEmpty)
        #expect(manifest.workflowID == "AHE")
        #expect(manifest.inputFiles.contains("run1.dat"))
        #expect(!manifest.outputImagePath.isEmpty)
        #expect(manifest.appVersion == "v3.2.6")
        #expect(manifest.axisMapping.xField == "X")
        #expect(manifest.axisMapping.yField == "Y")
    }

    @Test("manifest outputImagePath is library-root-relative (no leading slash)")
    func outputImagePathIsRelative() throws {
        let fixture = try Fixture326()
        defer { fixture.cleanup() }

        let payload = makePayload(sourceRef: "run1.dat")
        let result = try fixture.makePersistUseCase().execute(
            sampleKey: "S1", payload: payload, imageData: Data([0x00])
        )
        let manifest = try fixture.loadManifest(at: result.manifestPath)

        #expect(!manifest.outputImagePath.hasPrefix("/"))
        #expect(manifest.outputImagePath.hasSuffix(".png"))
    }

    @Test("manifest path itself is library-root-relative")
    func manifestPathIsRelative() throws {
        let fixture = try Fixture326()
        defer { fixture.cleanup() }

        let payload = makePayload(sourceRef: "run1.dat")
        let result = try fixture.makePersistUseCase().execute(
            sampleKey: "S1", payload: payload, imageData: Data([0x00])
        )

        // The path the Library index stores for the manifest.
        let saved = try #require(LoadLatestChartArtifactUseCase(pathResolver: fixture.resolver).execute(sampleKey: "S1"))
        #expect(!saved.manifestPath.hasPrefix("/"))
        #expect(saved.manifestPath.hasSuffix(".manifest.json"))
        #expect(saved.manifestPath == result.manifestPath)
    }

    // MARK: - Trace projection: reads from manifest, no recomputation

    @Test("projection fields match manifest exactly")
    func projectionFieldsMatchManifest() throws {
        let fixture = try Fixture326()
        defer { fixture.cleanup() }

        let payload = makePayload(sourceRef: "run1.dat",
                                  semanticParams: ["condition": "80K"])
        let result = try fixture.makePersistUseCase().execute(
            sampleKey: "S1", payload: payload, imageData: Data([0x00]),
            runID: "test-run-42", generatedAt: .distantPast, appVersion: "v3.2.6"
        )
        let manifest = try fixture.loadManifest(at: result.manifestPath)

        let projection = BuildRunTraceProjectionUseCase().execute(manifest: manifest)

        #expect(projection.runID == manifest.runID)
        #expect(projection.workflowID == manifest.workflowID)
        #expect(projection.inputFiles == manifest.inputFiles)
        #expect(projection.axisMapping == manifest.axisMapping)
        #expect(projection.semanticParams == manifest.semanticParams)
        #expect(projection.outputImagePath == manifest.outputImagePath)
        #expect(projection.generatedAt == manifest.generatedAt)
    }
}

// MARK: - Helpers

private func makePayload(
    sourceRef: String,
    xField: String = "X",
    yField: String = "Y",
    title: String = "Test",
    semanticParams: [String: String] = [:]
) -> WorkbenchPlotPayload {
    WorkbenchPlotPayload(
        workflowID: "AHE",
        workflowDisplayName: "AHE",
        title: title,
        axisMapping: WorkbenchAxisMapping(xField: xField, yField: yField),
        series: [WorkbenchPlotSeries(label: "S", x: [1.0], y: [1.0], sourceRef: sourceRef)],
        semanticParams: semanticParams
    )
}

// MARK: - Fixture

private struct Fixture326 {
    let rootURL: URL
    let resolver: LibraryPathResolver
    private let fm = FileManager.default

    init() throws {
        rootURL = fm.temporaryDirectory.appending(
            path: "spinlab-v326-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        resolver = LibraryPathResolver(libraryRootURL: rootURL)
    }

    func makePersistUseCase() -> PersistChartArtifactUseCase {
        PersistChartArtifactUseCase(writer: AtomicFileWriter(), pathResolver: resolver)
    }

    func loadManifest(at relativePath: String) throws -> WorkbenchRunManifest {
        let url = try resolver.absoluteURL(for: relativePath)
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(WorkbenchRunManifest.self, from: data)
    }

    func cleanup() { try? fm.removeItem(at: rootURL) }
}
