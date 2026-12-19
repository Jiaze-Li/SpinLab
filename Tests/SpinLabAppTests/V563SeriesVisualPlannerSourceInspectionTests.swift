import Foundation
import Testing
@testable import SpinLabApp

@Suite("V5.6.3 SeriesVisualPlanner source inspection")
struct V563SeriesVisualPlannerSourceInspectionTests {

    private func loadSource(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let url = root.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func extractFunction(_ name: String, from source: String) -> String? {
        guard let sig = source.range(of: "func \(name)") else { return nil }
        guard let open = source[sig.lowerBound...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var index = open
        while index < source.endIndex {
            let character = source[index]
            if character == "{" { depth += 1 }
            if character == "}" {
                depth -= 1
                if depth == 0 { return String(source[sig.lowerBound...index]) }
            }
            index = source.index(after: index)
        }
        return nil
    }

    private func assertActivePlannerFunction(_ function: String, context: String) {
        #expect(function.contains("SeriesVisualPlanner.plan("), "\(context) must route reorderable payloads through SeriesVisualPlanner")
        #expect(!function.contains("reverseSeriesForLegend: true"), "\(context) must not opt into reverseSeriesForLegend for active payloads")
        #expect(!function.contains("filterHiddenStackSeries("), "\(context) must not manually filter hidden series outside SeriesVisualPlanner")
    }

    @Test("active payload builders route through SeriesVisualPlanner")
    func activePayloadBuildersRouteThroughPlanner() throws {
        let aheSource = try loadSource("Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/BuildAHEPlotPayloadUseCase.swift")
        let xySource = try loadSource("Sources/SpinLabApp/Workbench/Workflows/XYRotation/Logic/XYRotationPlotRenderer.swift")
        let ivSource = try loadSource("Sources/SpinLabApp/Workbench/Workflows/IV/Logic/IVPlotRenderer.swift")
        let threeOmegaSource = try loadSource("Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift")

        let ahe = try #require(extractFunction("executePayloads", from: aheSource))
        let xy = try #require(extractFunction("makePlannedStackedRotationPayloads", from: xySource))
        let iv = try #require(extractFunction("makeStackedPayloads", from: ivSource))
        let threeOmegaStacked = try #require(extractFunction("makeStackedFieldSweepPayloads", from: threeOmegaSource))
        let threeOmegaRahe = try #require(extractFunction("makeCombinedRAHEVsTPayloads", from: threeOmegaSource))

        assertActivePlannerFunction(ahe, context: "AHE executePayloads")
        assertActivePlannerFunction(xy, context: "XY makePlannedStackedRotationPayloads")
        assertActivePlannerFunction(iv, context: "IV makeStackedPayloads")
        // The 3ω stacked loops go through the shared loop-drawing entry, which is the one place that calls the planner.
        let drawingSource = try loadSource("Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLoopDrawing.swift")
        let drawingPlan = try #require(extractFunction("plan", from: drawingSource))
        #expect(threeOmegaStacked.contains("ThreeOmegaLoopDrawing.plan("), "3ω makeStackedFieldSweepPayloads must plan through ThreeOmegaLoopDrawing")
        assertActivePlannerFunction(drawingPlan, context: "ThreeOmegaLoopDrawing.plan")
        #expect(!threeOmegaStacked.contains("reverseSeriesForLegend: true") && !threeOmegaStacked.contains("filterHiddenStackSeries("))
        assertActivePlannerFunction(threeOmegaRahe, context: "3ω makeCombinedRAHEVsTPayloads")
    }

    @Test("XY renders through the shared pipeline-input route")
    func xyLabelOrderBridgeRemovedFromProductionSources() throws {
        let storeSource = try loadSource("Sources/SpinLabApp/Workbench/Workflows/XYRotation/State/XYRotationWorkspaceStore.swift")
        // rxxVsPhi/rxyVsPhi render through the shared XY route, where TabRenderManager applies
        // title/axis/tick/series-label overrides.
        #expect(storeSource.contains("tabs.buildPipelineInput("))
    }

    @Test("3ω manifest cache ordering derives from planner output")
    func threeOmegaManifestCacheOrderingDerivesFromPlannerOutput() throws {
        let cacheSource = try loadSource("Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+ManifestCache.swift")
        // Field sweeps build their manifest in `fieldSweepManifestPayload`, shared by the page cache and
        // automatic plotting (#452).
        let buildPayload = try #require(extractFunction("fieldSweepManifestPayload", from: cacheSource))
        let helper = try #require(extractFunction("_plannedFieldSweepManifestSeries", from: cacheSource))

        #expect(buildPayload.contains("_plannedFieldSweepManifestSeries("))
        #expect(!buildPayload.contains("manifestOrderedFieldSweeps("))
        #expect(!buildPayload.contains("filterHiddenStackSeries("))
        #expect(!buildPayload.contains("stackingPolicy: .orderEnforcingVertical"))
        #expect(helper.contains("SeriesVisualPlanner.plan("))
        #expect(helper.contains("hiddenSeriesKeys: []"))
        #expect(helper.contains("stackingPolicy: .none"))
    }

    @Test("3ω field sweep tabs route through the shared XY pipeline-input builder")
    func threeOmegaFieldSweepTabsRouteThroughSharedPipelineInputBuilder() throws {
        // fieldSweep1omega/3omega no longer hand-assemble a WorkbenchRenderPipeline.Input
        // via a bespoke `_buildRenderer` + `renderR1omega`/`renderR3omega` pair. They
        // resolve a payload-only display payload and call `tabs.buildPipelineInput(...)`,
        // the same shared route RAHE/Hc/RT/Scaling (and XYRotation, since v5.5.4) use. The page and
        // automatic plotting (#452) prepare them in `ThreeOmegaFormalFigure.prepare`.
        let renderingSource = try loadSource("Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Rendering.swift")
        let figureSource = try loadSource("Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaFormalFigure.swift")

        #expect(renderingSource.contains("ThreeOmegaFormalFigure.prepare("))
        #expect(figureSource.contains("ThreeOmegaPlotComputation.displayPayload("))
        #expect(figureSource.contains("tabs.buildPipelineInput("))
    }
}
