import Foundation
import Testing
@testable import SpinLabApp

/// Gate 7.8E — Plot System structural boundary guards.
///
/// These tests protect ownership and dependency direction for the Plot System
/// module group as documented in MODULE_BOUNDARIES.md and PLOT_SYSTEM.md.
/// They do not enumerate interaction combinations; they lock the architecture
/// so Plot System features cannot collapse into one mixed owner again.
///
/// Invariants tested:
///   1. WorkbenchPlotCanvas is an interaction dispatcher: no preservation state, no editors.
///   2. WorkbenchPlottingStore is interaction-only and holds no run trace;
///      WorkbenchWorkspaceProviding composes both surfaces;
///      Cartesian XY shared state lives in WorkbenchCartesianXYPlottingStore.
///   3. Render pipeline and renderer stay one-way: no workflow store state.
@Suite("V7.8E Plot System Structural Boundary")
struct V78EPlotSystemStructuralBoundaryTests {

    // MARK: - Source-inspection helpers

    private static func source(at relativePath: String) throws -> String {
        let base = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // SpinLabAppTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        let url = base.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - 2. WorkbenchPlotCanvas is an interaction dispatcher, not a state owner

    @Test("WorkbenchPlotCanvas does not store canonical plot preservation state")
    func canvasDoesNotStorePreservationState() throws {
        let src = try Self.source(at: "Sources/SpinLabApp/Workbench/Modules/PlotSystem/Canvas/WorkbenchPlotCanvas.swift")
        // Canvas must not hold TabRenderState or TabRenderManager as stored properties
        // (var/let stored property patterns — "@State" or "var x: TabRenderState" etc.)
        #expect(!src.contains("TabRenderState("), "Canvas must not construct TabRenderState instances")
        #expect(!src.contains("TabRenderManager("), "Canvas must not construct TabRenderManager instances")
        // Canvas must not hold workflow store references
        #expect(!src.contains("AHEWorkspaceStore"), "Canvas must not reference AHEWorkspaceStore")
        #expect(!src.contains("XYRotationWorkspaceStore"), "Canvas must not reference XYRotationWorkspaceStore")
        #expect(!src.contains("ThreeOmegaWorkspaceStore"), "Canvas must not reference ThreeOmegaWorkspaceStore")
        // Nor declare canonical TabRenderState fields as its own stored properties.
        for field in ["titleOverride", "legendPoint", "seriesOrder", "xLabelOverride", "yLabelOverride"] {
            let found = src.range(of: "@State.*\(field)|var \(field)", options: .regularExpression) != nil
            #expect(!found, "Canvas must not declare \(field) as a stored property")
        }
        // Canvas hosts no editors (PLOT_SYSTEM.md); text and tick editing live in the controls surface.
        for editor in ["TextField(", "Picker(", "Stepper("] {
            #expect(!src.contains(editor), "Canvas must not host \(editor) editors")
        }
    }

    // MARK: - 3. Plot protocol surface is clean

    @Test("WorkbenchPlottingStore does not contain currentRunTrace")
    func plottingStoreHasNoRunTrace() throws {
        let src = try Self.source(at: "Sources/SpinLabApp/Workbench/Modules/PlotSystem/Contracts/WorkbenchPlottingStore.swift")
        // Verify the protocol body does not declare currentRunTrace
        // Find the protocol block for WorkbenchPlottingStore and check it has no currentRunTrace
        let lines = src.components(separatedBy: "\n")
        var inPlottingStore = false
        var braceDepth = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("protocol WorkbenchPlottingStore") {
                inPlottingStore = true
            }
            if inPlottingStore {
                braceDepth += line.filter { $0 == "{" }.count
                braceDepth -= line.filter { $0 == "}" }.count
                if trimmed.contains("currentRunTrace") {
                    Issue.record("WorkbenchPlottingStore must not contain currentRunTrace (Gate 7.8D resolved this)")
                }
                if braceDepth <= 0 && inPlottingStore && trimmed.contains("}") {
                    break
                }
            }
        }
        #expect(inPlottingStore, "protocol WorkbenchPlottingStore was not found — scan never ran")
        #expect(!src.contains("protocol WorkbenchRunTraceProviding"), "Plot System contract file must not contain WorkbenchRunTraceProviding")
    }

    @Test("WorkbenchWorkspaceProviding composes WorkbenchPlottingStore and WorkbenchRunTraceProviding")
    func workspaceProvidingComposesBoth() throws {
        let src = try Self.source(at: "Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceProvider.swift")
        // The protocol declaration line must include both
        guard let declLine = src.components(separatedBy: "\n").first(where: { $0.contains("protocol WorkbenchWorkspaceProviding") }) else {
            Issue.record("WorkbenchWorkspaceProviding declaration not found")
            return
        }
        #expect(declLine.contains("WorkbenchPlottingStore"), "WorkbenchWorkspaceProviding must inherit WorkbenchPlottingStore")
        #expect(declLine.contains("WorkbenchRunTraceProviding"), "WorkbenchWorkspaceProviding must inherit WorkbenchRunTraceProviding")
    }

    @Test("WorkbenchPlottingStore remains interaction-only")
    func plottingStoreIsInteractionOnly() throws {
        let src = try Self.source(at: "Sources/SpinLabApp/Workbench/Modules/PlotSystem/Contracts/WorkbenchPlottingStore.swift")
        let lines = src.components(separatedBy: "\n")
        var inPlottingStore = false
        var braceDepth = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("protocol WorkbenchPlottingStore") {
                inPlottingStore = true
            }
            if inPlottingStore {
                braceDepth += line.filter { $0 == "{" }.count
                braceDepth -= line.filter { $0 == "}" }.count
                #expect(!trimmed.contains("globalPlotDefaults"), "WorkbenchPlottingStore must not expose globalPlotDefaults")
                #expect(!trimmed.contains("showPlotGrid"), "WorkbenchPlottingStore must not expose showPlotGrid")
                #expect(!trimmed.contains("seriesRenderMode"), "WorkbenchPlottingStore must not expose seriesRenderMode")
                #expect(!trimmed.contains("chartStyleOverrides"), "WorkbenchPlottingStore must not expose chartStyleOverrides")
                if braceDepth <= 0 && trimmed.contains("}") {
                    break
                }
            }
        }
        #expect(inPlottingStore, "protocol WorkbenchPlottingStore was not found — scan never ran")

        // The shared display state belongs to the Cartesian XY protocol instead.
        let declLine = try #require(lines.first { $0.contains("protocol WorkbenchCartesianXYPlottingStore") })
        #expect(declLine.contains("WorkbenchPlottingStore"), "Cartesian XY protocol must compose WorkbenchPlottingStore")
        #expect(declLine.contains("WorkbenchGlobalPlotDefaultsProviding"), "Cartesian XY protocol must compose WorkbenchGlobalPlotDefaultsProviding")
        for field in ["var showPlotGrid", "var seriesRenderMode", "var chartStyleOverrides", "var globalPlotDefaults"] {
            #expect(src.contains(field), "\(field) must be declared in the plotting store contracts")
        }
    }

    // MARK: - 5. Render pipeline stays one-way

    @Test("WorkbenchRenderPipeline does not reference workflow store state")
    func renderPipelineIsOneWay() throws {
        let src = try Self.source(at: "Sources/SpinLabApp/Workbench/Modules/PlotSystem/Pipeline/WorkbenchRenderPipeline.swift")
        #expect(!src.contains("cachedSearchResults"), "Render pipeline must not reference cachedSearchResults")
        #expect(!src.contains("selectedSearchResultIDs"), "Render pipeline must not reference selectedSearchResultIDs")
        #expect(!src.contains("ingestionResult"), "Render pipeline must not reference ingestionResult")
        #expect(!src.contains("currentRunTrace"), "Render pipeline must not reference currentRunTrace")
        #expect(!src.contains("AHEWorkspaceStore"), "Render pipeline must not import AHEWorkspaceStore")
        #expect(!src.contains("XYRotationWorkspaceStore"), "Render pipeline must not import XYRotationWorkspaceStore")
        #expect(!src.contains("ThreeOmegaWorkspaceStore"), "Render pipeline must not import ThreeOmegaWorkspaceStore")
    }

    @Test("WorkbenchChartRenderer does not reference workflow store state")
    func chartRendererIsOneWay() throws {
        let src = try Self.source(at: "Sources/SpinLabApp/Workbench/V3/WorkbenchChartRenderer.swift")
        #expect(!src.contains("cachedSearchResults"), "Renderer must not reference cachedSearchResults")
        #expect(!src.contains("ingestionResult"), "Renderer must not reference ingestionResult")
        #expect(!src.contains("currentRunTrace"), "Renderer must not reference currentRunTrace")
        #expect(!src.contains("AHEWorkspaceStore"), "Renderer must not import AHEWorkspaceStore")
        #expect(!src.contains("XYRotationWorkspaceStore"), "Renderer must not import XYRotationWorkspaceStore")
        #expect(!src.contains("ThreeOmegaWorkspaceStore"), "Renderer must not import ThreeOmegaWorkspaceStore")
    }

    // MARK: - 7. Copy PNG context menu block does not call mutation callbacks
}
