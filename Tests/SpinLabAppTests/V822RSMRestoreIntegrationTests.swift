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

}
