import Foundation
import Testing
@testable import SpinLabApp

/// Manual real-file smoke test against a representative Asylum Research `.ibw` on this development
/// machine. The file is never committed to the repo — opt in when changing AFM code with:
/// `SPINLAB_REAL_AFM_FILES=1 swift test --filter "AFMReal(FileSmoke|DataAcceptance)Tests"`
@Suite("AFM real-file smoke (manual opt-in)")
struct AFMRealFileSmokeTests {

    private static let candidatePaths: [String] = [
        AFMLocalSample.lno22.url.path,
        "/Users/jack/Library/Group Containers/UBF8T346G9.OneDriveStandaloneSuite/OneDrive - National University of Singapore.noindex/OneDrive - National University of Singapore/Desktop/Y1 MRAM/experiment results/sample data/LiJiaze AFM/LSMO/LSMO13_CONTACT_0000.ibw",
    ]

    private static func locateRepresentativeFile() -> URL? {
        for path in candidatePaths where FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            if let handle = try? FileHandle(forReadingFrom: url),
               let firstByte = try? handle.read(upToCount: 1)?.first,
               firstByte != 0 {
                return url
            }
        }
        return nil
    }

    @Test(
        "representative file parses as 256×256×3, ~20µm×20µm, defaulting to Height",
        .enabled(if: ProcessInfo.processInfo.environment["SPINLAB_REAL_AFM_FILES"] == "1",
                 "SPINLAB_REAL_AFM_FILES=1 not set (manual real-AFM check)"),
        .enabled(if: Self.locateRepresentativeFile() != nil,
                 "optional local AFM sample unavailable: absent, unopenable, empty or starting with a zero byte (cloud placeholder)")
    )
    func representativeFileSmoke() throws {
        let url = try #require(Self.locateRepresentativeFile())

        let output = try AFMInputAdapter.load(fileURL: url)
        let dataset = output.dataset

        #expect(dataset.xCoordinates.count == 256)
        #expect(dataset.yCoordinates.count == 256)
        #expect(dataset.channels.count == 3)

        let labels = Set(dataset.channels.map(\.sourceLabel))
        #expect(labels == ["HeightRetrace", "DeflectionRetrace", "ZSensorRetrace"])

        let xSpan = dataset.xCoordinates.last! - dataset.xCoordinates.first!
        let ySpan = dataset.yCoordinates.last! - dataset.yCoordinates.first!
        #expect(abs(xSpan - 20.0) < 0.1, "expected ~20 µm fast-scan span, got \(xSpan)")
        #expect(abs(ySpan - 20.0) < 0.1, "expected ~20 µm slow-scan span, got \(ySpan)")

        let resolution = AFMChannelResolver.resolveDefaultChannel(in: dataset.channels)
        #expect(resolution.channel?.sourceLabel == "HeightRetrace")
        #expect(resolution.warning == nil)

        let height = dataset.channels.first { $0.sourceLabel == "HeightRetrace" }!
        #expect(height.canonicalUnit == "nm")
        #expect(height.provenance.planefit != nil, "source Planefit/Flatten provenance should be traceable")

        // Source provenance is captured but must not silently flip on SpinLab's own processing —
        // that policy lives in AFMProcessingConfiguration's default (Phase 3), not here; this
        // test only asserts the provenance itself round-trips through the adapter.
        #expect(dataset.sourceMetadata.sourceWidth == 256)
        #expect(dataset.sourceMetadata.sourceHeight == 256)
    }
}
