import Foundation
import Testing
@testable import SpinLabApp

// MARK: - Restore envelope helper

private struct RSMRestoreEnvelope: Codable, Hashable, Sendable {
    var packState: RSMPackState
    var displayState: HeatmapTabRenderState
}

private func makeEnvelope(
    sourceIdentity: String,
    detectorColumnName: String,
    activeView: RSMView = .hl,
    displayState: HeatmapTabRenderState = .init()
) -> RSMRestoreEnvelope {
    RSMRestoreEnvelope(
        packState: RSMPackState(
            sourceFileIdentity: sourceIdentity,
            detectorColumnName: detectorColumnName,
            activeView: activeView
        ),
        displayState: displayState
    )
}

// MARK: - RSM restore integration tests

@Suite("RSM restore integration")
struct V822RSMRestoreIntegrationTests {

    @Test("Encoded restore does not require rendered PNG")
    func encodedRestoreDoesNotRequireRenderedPNG() throws {
        let envelope = makeEnvelope(
            sourceIdentity: "/tmp/rsm-restore-codable.dat",
            detectorColumnName: "Detector",
            activeView: .hl
        )

        let data = try JSONEncoder().encode(envelope)
        let json = String(decoding: data, as: UTF8.self)

        #expect(!json.contains("imageData"))
        #expect(!json.contains("renderedPNG"))
        #expect(!json.contains("png"))
    }

}
