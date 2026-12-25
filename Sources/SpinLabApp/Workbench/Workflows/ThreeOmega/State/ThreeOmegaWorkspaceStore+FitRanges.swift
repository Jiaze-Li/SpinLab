import Foundation

/// Adds and removes the 3ω fit ranges.
@MainActor
extension ThreeOmegaWorkspaceStore {
    // MARK: - Fit range management

    func addFitRange() {
        fitRanges.append(ThreeOmegaFitRange())
    }

    func removeFitRange(id: UUID) {
        guard fitRanges.count > 1 else { return }
        fitRanges.removeAll { $0.id == id }
    }

}
