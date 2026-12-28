import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

// Read-only conveniences over live Inbox routing that only tests call (dead-code batch 6, #363), and input folders for tests.

extension SpinLabAppState {
    var pendingDrawerMatchByID: [UUID: Bool] {
        Dictionary(uniqueKeysWithValues: inboxFeatureStore.pendingImports.map { pending in
            let presentation = pendingRoutePresentation(for: pending)
            return (pending.id, presentation.isLibraryMatched)
        })
    }

    func pendingRoutePlan(for pending: SpinLabDomain.PendingImport) -> SpinLabDomain.RoutePlan {
        inboxFeatureStore.pendingRoutePlan(for: pending)
    }

    func matchedExistingLibraryDrawer(sampleInput: String) -> String? {
        inboxFeatureStore.inboxRoutingState.matchedExistingLibraryDrawer(sampleInput: sampleInput)
    }

    func cachedPendingRoutingSnapshot(for pendingID: UUID) -> SpinLabDomain.PendingRoutingSnapshot? {
        inboxFeatureStore.cachedPendingRoutingSnapshot(for: pendingID)
    }
}

extension V2TargetApplyResult {
    var isSourceUnavailable: Bool {
        if case .sourceUnavailable = standardize { return true }
        return false
    }
}

/// A new folder for a test's input files. The name reader also reads folder names, so the random part has no digits:
/// a UUID with `-289C-` in it reads as 289 °C (#917).
func makeTestInputFolder(_ prefix: String) throws -> URL {
    let random = String(UUID().uuidString.lowercased().filter { $0 != "-" }.map { $0.isNumber ? "x" : $0 })
    let url = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(random)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}
