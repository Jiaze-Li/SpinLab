import Foundation
import SwiftUI
import Testing
@testable import SpinLabApp

/// Registry-driven contract: members come from `WorkbenchWorkflowKind.allCases`, so a newly
/// added workflow is checked without editing a test list (spec CS-31, AC7).
@MainActor
@Suite("Controls Contract — registry", .rulesGlobalState)
struct ControlsContractRegistryTests {
    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Every Plot Mode the workflow's real descriptor renders. 3ω picks its mode from the active tab.
    private func plotModes(_ kind: WorkbenchWorkflowKind) -> Set<WorkbenchPlotMode> {
        let appState = SpinLabAppState()
        func mode() -> WorkbenchPlotMode {
            kind.controlsDescriptor(appState: appState, globalPlotDefaults: .constant([:])).plot.mode
        }
        guard kind == .threeOmega else { return [mode()] }
        return Set(ThreeOmegaWorkbenchTab.allCases.map { tab in
            appState.workbench.threeOmegaWorkspace.tabs.activeTab = tab
            return mode()
        })
    }

    @Test("Every workflow's Plot Modes match the spec's workflow table", arguments: WorkbenchWorkflowKind.allCases)
    func plotModesMatchSpec(kind: WorkbenchWorkflowKind) {
        // Exhaustive: a new workflow must state its spec row here.
        let spec: Set<WorkbenchPlotMode> = switch kind {
        case .ahe, .iv, .rt, .xyRotation: [.cartesianXY]
        case .threeOmega: [.cartesianXY, .dualAxis]
        case .rsm, .afm: [.heatmap]
        }
        #expect(plotModes(kind) == spec)
    }

    @Test("No migration allow-list remains: every workflow mounts through the Surface")
    func noLegacyAllowList() {
        let allowList = repoRoot().appendingPathComponent("scripts/controls_contract_legacy_allowlist.txt")
        #expect(!FileManager.default.fileExists(atPath: allowList.path), "the legacy allow-list must stay deleted")
    }
}

@Suite("Controls Contract — AST guard on the real tree")
struct ControlsContractGuardTests {
    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test("The AST guard accepts the real source tree")
    func guardAcceptsRealTree() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [repoRoot().appendingPathComponent("scripts/check_controls_contract.sh").path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // Drain while the child is running: waiting first can deadlock on a full pipe.
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(output)")
    }
}
