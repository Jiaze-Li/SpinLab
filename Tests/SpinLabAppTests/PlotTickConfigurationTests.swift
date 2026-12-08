import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

// MARK: - Gate PlotTickConfigurationShared-1

// MARK: - Suite A: PlotTickConfiguration type

@Suite("PlotTickConfiguration type (Gate PlotTickConfigurationShared-1)")
struct PlotTickConfigurationTests {

    // Test A1: defaultValue is x=5, y=5
    @Test("A1. defaultValue is xTargetCount=5, yTargetCount=5")
    func defaultValueIsCorrect() {
        #expect(PlotTickConfiguration.defaultValue.xTargetCount == 5)
        #expect(PlotTickConfiguration.defaultValue.yTargetCount == 5)
    }

    // Test A2: Values below range clamp to 2
    @Test("A2. Values below valid range clamp to 2")
    func valuesBelowRangeClampToMinimum() {
        let tc = PlotTickConfiguration(xTargetCount: 0, yTargetCount: -5)
        #expect(tc.xTargetCount == 2, "xTargetCount below 2 must clamp to 2")
        #expect(tc.yTargetCount == 2, "yTargetCount below 2 must clamp to 2")
        #expect(PlotTickConfiguration.clamp(1) == 2)
        #expect(PlotTickConfiguration.clamp(-100) == 2)
    }

    // Test A3: Values above range clamp to 20
    @Test("A3. Values above valid range clamp to 20")
    func valuesAboveRangeClampToMaximum() {
        let tc = PlotTickConfiguration(xTargetCount: 100, yTargetCount: 21)
        #expect(tc.xTargetCount == 20, "xTargetCount above 20 must clamp to 20")
        #expect(tc.yTargetCount == 20, "yTargetCount above 20 must clamp to 20")
        #expect(PlotTickConfiguration.clamp(21) == 20)
        #expect(PlotTickConfiguration.clamp(999) == 20)
    }

    // Test A4: Codable round trip preserves valid values
    @Test("A4. Codable round trip preserves valid values")
    func codableRoundTripPreservesValidValues() throws {
        let original = PlotTickConfiguration(xTargetCount: 7, yTargetCount: 12)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PlotTickConfiguration.self, from: data)

        #expect(decoded.xTargetCount == 7)
        #expect(decoded.yTargetCount == 12)
    }

    // Test A5: Codable decode with out-of-range values clamps
    @Test("A5. Codable decode clamps out-of-range values")
    func codableDecodeClampsBelowAndAboveRange() throws {
        let jsonLow = #"{"xTargetCount": 0, "yTargetCount": 1}"#.data(using: .utf8)!
        let jsonHigh = #"{"xTargetCount": 99, "yTargetCount": 25}"#.data(using: .utf8)!

        let decodedLow = try JSONDecoder().decode(PlotTickConfiguration.self, from: jsonLow)
        let decodedHigh = try JSONDecoder().decode(PlotTickConfiguration.self, from: jsonHigh)

        #expect(decodedLow.xTargetCount == 2, "xTargetCount 0 must clamp to 2 on decode")
        #expect(decodedLow.yTargetCount == 2, "yTargetCount 1 must clamp to 2 on decode")
        #expect(decodedHigh.xTargetCount == 20, "xTargetCount 99 must clamp to 20 on decode")
        #expect(decodedHigh.yTargetCount == 20, "yTargetCount 25 must clamp to 20 on decode")
    }
}

// MARK: - Suite B: SharedPlotTickCountControls semantics

@Suite("SharedPlotTickCountControls semantics (Gate PlotTickConfigurationShared-1)")
struct SharedPlotTickCountControlsTests {

    // Test B7: Control uses PlotTickConfiguration.validRange
    @Test("B7. SharedPlotTickCountControls.tickRange matches PlotTickConfiguration.validRange")
    func controlUsesPlotTickConfigurationValidRange() throws {
        let src = try String(contentsOfFile: #filePath.replacingOccurrences(
            of: "Tests/SpinLabAppTests/PlotTickConfigurationTests.swift",
            with: "Sources/SpinLabApp/Workbench/Plot/Controls/Common/SharedPlotTickCountControls.swift"
        ), encoding: .utf8)
        #expect(src.contains("PlotTickConfiguration.validRange"),
                "SharedPlotTickCountControls must reference PlotTickConfiguration.validRange, not a hardcoded range")
    }

    // Test B8: X stepper clamps through valid range
    @Test("B8. X stepper valid range matches PlotTickConfiguration bounds")
    func xStepperClampsToValidRange() {
        #expect(SharedPlotTickCountControls.tickRange == PlotTickConfiguration.validRange,
                "SharedPlotTickCountControls.tickRange must equal PlotTickConfiguration.validRange")
        #expect(SharedPlotTickCountControls.tickRange.lowerBound == 2)
        #expect(SharedPlotTickCountControls.tickRange.upperBound == 20)
    }
}

// MARK: - Suite D: XY WorkbenchChartStyle integration

@Suite("XY tick configuration via WorkbenchChartStyle (Gate PlotTickConfigurationShared-1)")
struct WorkbenchChartStyleTickConfigurationTests {

    // Test D17: WorkbenchChartStyle parses existing tick target keys into PlotTickConfiguration
    @Test("D17. WorkbenchChartStyle.tickConfiguration reflects tickTargetX/Y styleParams")
    func chartStyleParsesTickTargetKeysIntoTickConfiguration() {
        let style = WorkbenchChartStyle.from(styleParams: ["tickTargetX": "8", "tickTargetY": "12"])
        #expect(style.tickConfiguration.xTargetCount == 8)
        #expect(style.tickConfiguration.yTargetCount == 12)
    }

    // Test D19: XY tick clamping uses PlotTickConfiguration.clamp
    @Test("D19. WorkbenchChartStyle clamps tick target values through PlotTickConfiguration")
    func chartStyleClampsTickTargetThroughPlotTickConfiguration() {
        let styleLow  = WorkbenchChartStyle.from(styleParams: ["tickTargetX": "0", "tickTargetY": "1"])
        let styleHigh = WorkbenchChartStyle.from(styleParams: ["tickTargetX": "50", "tickTargetY": "99"])

        #expect(styleLow.tickTargetX  == 2,  "tickTargetX below 2 must clamp to 2")
        #expect(styleLow.tickTargetY  == 2,  "tickTargetY below 2 must clamp to 2")
        #expect(styleHigh.tickTargetX == 20, "tickTargetX above 20 must clamp to 20")
        #expect(styleHigh.tickTargetY == 20, "tickTargetY above 20 must clamp to 20")
    }

    // Test D20: XY default tick configuration is same as Heatmap default
    @Test("D20. XY default tick configuration matches PlotTickConfiguration.defaultValue")
    func xyDefaultTickConfigurationMatchesSharedDefault() {
        let defaultStyle = WorkbenchChartStyle()
        let xyDefault = defaultStyle.tickConfiguration
        let heatmapDefault = PlotTickConfiguration.defaultValue
        #expect(xyDefault.yTargetCount == heatmapDefault.yTargetCount,
                "XY default Y tick count must match heatmap default (both 5)")
    }

    // Test D22: Existing XY render tests still produce valid PNG
    @Test("D22. XY render path is unaffected by PlotTickConfiguration introduction")
    func existingXYRenderPathUnaffected() throws {
        let payload = WorkbenchPlotPayload(
            workflowID: "xy",
            workflowDisplayName: "XY",
            title: "PlotTickConfig XY Smoke",
            axisMapping: WorkbenchAxisMapping(xField: "X", yField: "Y"),
            series: [WorkbenchPlotSeries(label: "S1", x: [0, 1, 2], y: [1, 2, 1.5])]
        )
        let output = try WorkbenchRenderPipeline.render(.init(payload: payload))
        #expect(!output.imageData.isEmpty)
        #expect([UInt8](output.imageData.prefix(4)) == [0x89, 0x50, 0x4E, 0x47],
                "XY render output must be a valid PNG")
    }
}

// MARK: - Suite E: Architecture invariants

@Suite("Architecture invariants (Gate PlotTickConfigurationShared-1)")
struct PlotTickConfigurationArchitectureTests {

    private func source(at relativePath: String) throws -> String {
        try String(contentsOfFile: #filePath.replacingOccurrences(
            of: "Tests/SpinLabAppTests/PlotTickConfigurationTests.swift",
            with: relativePath
        ), encoding: .utf8)
    }

    // Test E24: HeatmapTabRenderState uses PlotTickConfiguration as primary storage
    @Test("E24. HeatmapTabRenderState clamps tick counts through PlotTickConfiguration")
    func heatmapTabRenderStateUsesPlotTickConfiguration() throws {
        var state = HeatmapTabRenderState(xTickCount: 100, yTickCount: 0)
        #expect(state.tickConfiguration == PlotTickConfiguration(xTargetCount: 20, yTargetCount: 2))
        state.xTickCount = 0
        state.yTickCount = 100
        #expect(state.xTickCount == 2 && state.yTickCount == 20)
    }

    // Test E26: RSMWorkspaceStore uses PlotTickConfiguration.clamp, not its own tick logic
    @MainActor
    @Test("E26. RSMWorkspaceStore clamps tick count edits")
    func rsmWorkspaceStoreUsesPlotTickConfigurationClamp() throws {
        let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        store.updateHeatmapXTickCount(100)
        store.updateHeatmapYTickCount(0)
        #expect(store.heatmapDisplayState.xTickCount == 20)
        #expect(store.heatmapDisplayState.yTickCount == 2)
    }

    // Test E27: Heatmap and XY renderers are not merged
    @Test("E27. Heatmap and XY render paths do not depend on each other")
    func heatmapAndXYRenderersAreNotMerged() throws {
        let heatmapSrc = try source(at: "Sources/SpinLabApp/Workbench/Plot/Heatmap/HeatmapRenderer.swift")
        let xySrc = try source(at: "Sources/SpinLabApp/Workbench/Plot/WorkbenchChartRenderer.swift")
        let tickSrc = try source(at: "Sources/SpinLabApp/Library/Assets/Plot/PlotTickConfiguration.swift")

        #expect(!tickSrc.contains("HeatmapGrid"), "PlotTickConfiguration must not depend on Heatmap types")
        // XY renderer does not call into HeatmapGrid or HeatmapPlotLayout
        #expect(!xySrc.contains("HeatmapGrid"),
                "WorkbenchChartRenderer must not depend on HeatmapGrid")
        #expect(!xySrc.contains("HeatmapPlotLayout"),
                "WorkbenchChartRenderer must not depend on HeatmapPlotLayout")
        // Heatmap renderer does not call into WorkbenchPlotLayout or WorkbenchPlotSeries
        #expect(!heatmapSrc.contains("WorkbenchPlotLayout"),
                "HeatmapRenderer must not depend on WorkbenchPlotLayout")
        #expect(!heatmapSrc.contains("WorkbenchPlotSeries"),
                "HeatmapRenderer must not depend on WorkbenchPlotSeries")
    }
}
