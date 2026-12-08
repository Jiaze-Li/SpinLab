import Foundation
import Testing
@testable import SpinLabApp

/// Regression guards for the P1 fix on PR #155: hosted panes must stay in
/// the same SwiftUI hierarchy as `RootSplitView` so `@Environment` values
/// (`SpinLabAppState`, `\.openWindow`, …) resolve inside Navigation/Primary/
/// Detail content. The prior `AppWorkspaceSplitView` (an `NSViewRepresentable`
/// wrapping three independent `NSHostingView` roots) broke that — SwiftUI
/// environment does not cross an `NSHostingView` boundary implicitly.
/// See `docs/architecture/workbench/WORKBENCH_LAYOUT_OWNERSHIP_AUDIT.md`.
@Suite("AppWorkspaceShell environment-boundary contract")
struct AppWorkspaceShellContractTests {

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // SpinLabAppTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
    }

    private func loadSource(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot().appendingPathComponent(relativePath), encoding: .utf8)
    }

    // INV-2: no NSHostingView is constructed for Navigation/Primary/Detail workspace pane
    // content specifically (the UI/ directory that owns app-wide workspace rendering).
    // Other NSViewRepresentable/NSHostingView usage elsewhere in the app — e.g. plot canvas
    // mouse tracking — is unrelated to this contract and out of scope.
    @Test("No NSHostingView is constructed for workspace pane content")
    func noNestedHostingViewForPanes() throws {
        let workspaceUIFiles = ["AppWorkspaceShell.swift", "WorkspaceDivider.swift", "WorkspaceLayoutState.swift"]
        for filename in workspaceUIFiles {
            let source = try loadSource("Sources/SpinLabApp/Shared/UI/\(filename)")
            #expect(!source.contains("NSHostingView("), "\(filename) must not construct an NSHostingView for pane content")
        }
    }

}
