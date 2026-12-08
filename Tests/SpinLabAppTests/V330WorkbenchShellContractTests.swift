import Foundation
import Testing
@testable import SpinLabApp

// MARK: - App-wide single-workspace ownership regression guard
//
// Source-inspection guard for the app-wide three-pane workspace rewrite:
// Inbox/Library/Workbench must never own an independent split layout — only
// `AppWorkspaceShell` may construct the main workspace geometry (a pure
// SwiftUI `GeometryReader`/`HStack` composition, not an `NSSplitView`). This
// supersedes the earlier Workbench-only "single AppColumnShell" guard, which
// is now obsolete: `AppColumnShell` no longer exists in the tree. See
// `docs/architecture/workbench/WORKBENCH_LAYOUT_OWNERSHIP_AUDIT.md`.
@Suite("App-wide workspace ownership regression guard")
struct AppWorkspaceOwnershipRegressionTests {

    private static let workflowViewFiles = [
        "AHEWorkspaceView.swift",
        "IVWorkspaceView.swift",
        "ThreeOmegaWorkspaceView.swift",
        "XYRotationWorkspaceView.swift",
        "RTWorkspaceView.swift",
        "RSMWorkspaceView.swift",
        "AFMWorkspaceView.swift",
    ]

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // SpinLabAppTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
    }

    private func loadSource(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot().appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func loadWorkbenchSource(_ filename: String) throws -> String {
        try String(contentsOf: workbenchSourceURL(filename, projectRoot: repoRoot()), encoding: .utf8)
    }

    private func allSwiftFiles() throws -> [URL] {
        try requiredSwiftFiles(under: repoRoot().appendingPathComponent("Sources/SpinLabApp"))
    }

    // INV-2: exactly one AppWorkspaceShell( call site in the whole app.
    @Test("Exactly one AppWorkspaceShell call site exists")
    func exactlyOneWorkspaceShellCallSite() throws {
        var callSites: [String] = []
        for file in try allSwiftFiles() {
            let source = try String(contentsOf: file, encoding: .utf8)
            if source.contains("AppWorkspaceShell {") || source.contains("AppWorkspaceShell(") {
                callSites.append(file.lastPathComponent)
            }
        }
        #expect(callSites == ["RootSplitView.swift"],
                "AppWorkspaceShell must be constructed only by RootSplitView; found in: \(callSites)")
    }

    // INV-5: Workbench workflow dispatch happens inside WorkbenchPrimaryView/WorkbenchDetailView,
    // not around a per-workflow split owner (WorkbenchWorkflowSplitView no longer exists).
    @Test("Workbench routes .workflow through WorkflowWorkspaceRegistry from WorkbenchPrimaryView/WorkbenchDetailView")
    func workbenchRoutesThroughRegistry() throws {
        let source = try loadWorkbenchSource("WorkbenchView.swift")
        #expect(source.contains("WorkflowWorkspaceRegistry.leftContent(for:"))
        #expect(source.contains("WorkflowWorkspaceRegistry.rightContent(for:"))
    }

    @Test("Workflow views build the shared left column and own no split layout")
    func workflowViewsUseLeftColumnDirectly() throws {
        for file in Self.workflowViewFiles {
            let source = try loadWorkbenchSource(file)
            #expect(source.contains("WorkflowWorkspaceLeftColumn("), "\(file) must construct WorkflowWorkspaceLeftColumn directly")
            #expect(!source.contains("HSplitView"), "\(file) must not own a split layout")
        }
    }
}
