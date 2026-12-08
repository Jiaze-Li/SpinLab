import Testing
import Foundation
@testable import SpinLabApp

// Phase 3g: RT PPMS .dat migration to the shared PPMSDATLoader (mirrors Phase 3f's AHE
// migration). Architecture guards proving RT's raw PPMS parsing now goes exclusively through
// PPMSDATLoader, with no second active raw PPMS parser left for RT and no RT-specific
// interpretation (bridge -> Rxx, Resistance/Resistivity fallback) leaking into the shared loader.

@Suite("Phase 3g RT PPMSDATLoader Migration")
struct V3gRTPPMSDATLoaderMigrationTests {

    private static let projectRoot: URL = {
        let thisFile = URL(fileURLWithPath: #filePath)
        return thisFile
            .deletingLastPathComponent()  // SpinLabAppTests/
            .deletingLastPathComponent()  // Tests/
            .deletingLastPathComponent()  // project root
    }()

    @Test("RTPPMSDatParser no longer performs [Header]/[Data] grammar detection itself")
    func noDuplicateHeaderScanForRT() throws {
        let adapterURL = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Workbench/Workflows/RT/Logic/RTPPMSDatParser.swift")
        let contents = try String(contentsOf: adapterURL, encoding: .utf8)
        #expect(!contents.contains("firstIndex(where:"),
                "RTPPMSDatParser must not re-implement [Header]/[Data] line scanning — that belongs to PPMSDATLoader only")
        #expect(!contents.contains(".components(separatedBy: \",\")"),
                "RTPPMSDatParser must not re-implement CSV row splitting — PPMSDATLoader already provides parsed rows")
        #expect(contents.contains("PPMSDATLoader().loadRawTable"),
                "RTPPMSDatParser must delegate raw parsing to PPMSDATLoader")
    }
}
