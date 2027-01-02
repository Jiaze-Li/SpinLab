import Foundation
@testable import SpinLabApp

/// Stands in for the 3ω calculation where a test is about something else: by default SpinLab computes nothing and every
/// number is stored as entered. `ResearchEvidenceFillingTests` uses the real one.
struct ResearchEvidenceStandIn: ResearchEvidenceFilling {
    var answer: @Sendable (ResearchEvidence) -> ResearchEvidenceOutcome = { _ in .notComputable }

    func outcomes(for evidence: [ResearchEvidence], rootURL: URL, assets: LibraryAssetService) throws -> [ResearchEvidenceOutcome] {
        evidence.map(answer)
    }

    func toolResults(_ ids: [String], rootURL: URL, assets: LibraryAssetService) throws -> (results: [ResearchToolResult], problems: [String]) {
        ([], ids.map { "Tool result \($0): not in this test" })
    }
}
