import Foundation
import XCTest
@testable import SpinLabApp

/// Regression for the 2x-PNG hit-test mapping: layout rects are in logical
/// renderer space (options.width × options.height), not the rendered image's
/// pixel space (logical × pixelScale). The on-screen mapping must divide by
/// the logical size, otherwise hit rects collapse to the upper-left quadrant.
final class V535HitRectScreenMappingTests: XCTestCase {

    func testCgToScreenUsesLogicalRendererSize() {
        let logical = CGSize(width: 800, height: 600)
        let fitted = CGRect(x: 0, y: 0, width: 800, height: 600)

        // Hit rect spanning the full plot width (in logical CG space).
        let cgRect = CGRect(x: 100, y: 540, width: 600, height: 30)

        let screen = WorkbenchPlotLayout.cgToScreen(
            cgRect,
            fittedIn: fitted,
            rendererWidth:  logical.width,
            rendererHeight: logical.height
        )

        XCTAssertEqual(screen.minX,  100, accuracy: 0.5)
        XCTAssertEqual(screen.width, 600, accuracy: 0.5)
        XCTAssertEqual(screen.height, 30, accuracy: 0.5)
    }

    func testLayoutTitleRectMapsToTopBand() {
        let payload = WorkbenchPlotPayload(
            workflowID: "test",
            workflowDisplayName: "WF",
            title: "Title",
            axisMapping: WorkbenchAxisMapping(xField: "x", yField: "y"),
            series: [WorkbenchPlotSeries(label: "A", x: [0, 1], y: [0, 1])]
        )
        let layout = WorkbenchPlotLayout.compute(
            options: .init(),
            payload: payload,
            legendPoint: nil
        )

        XCTAssertEqual(layout.rendererSize.width,  800, accuracy: 0.001)
        XCTAssertEqual(layout.rendererSize.height, 600, accuracy: 0.001)

        let fitted = CGRect(x: 0, y: 0, width: 800, height: 600)
        let titleScreen = WorkbenchPlotLayout.cgToScreen(
            layout.titleHitRect,
            fittedIn: fitted,
            rendererWidth:  layout.rendererSize.width,
            rendererHeight: layout.rendererSize.height
        )

        XCTAssertLessThan(titleScreen.minY, 60)
        XCTAssertGreaterThan(titleScreen.width, 400)
    }

    func testCoordinateContextUsesContainerWidthForDisplayRect() {
        let rendererSize = CGSize(width: 800, height: 600)
        let imageSize = CGSize(width: 800, height: 600)

        let narrowContainer = CGSize(width: 400, height: 400)
        let wideContainer = CGSize(width: 600, height: 400)

        guard let narrow = CoordinateContext(
            rendererSize: rendererSize,
            imageSize: imageSize,
            containerSize: narrowContainer
        ) else {
            XCTFail("Expected narrow context"); return
        }
        guard let wide = CoordinateContext(
            rendererSize: rendererSize,
            imageSize: imageSize,
            containerSize: wideContainer
        ) else {
            XCTFail("Expected wide context"); return
        }

        XCTAssertEqual(narrow.displayRect.width, narrowContainer.width, accuracy: 0.01)
        XCTAssertEqual(wide.displayRect.width, wideContainer.width, accuracy: 0.01)
        XCTAssertGreaterThan(wide.displayRect.width, narrow.displayRect.width)
        XCTAssertEqual(narrow.displayRect.height / narrow.displayRect.width, 0.75, accuracy: 0.0001)
        XCTAssertEqual(wide.displayRect.height / wide.displayRect.width, 0.75, accuracy: 0.0001)
    }

    func testCoordinateContextIgnoresExtraContainerHeightAndStartsAtOrigin() {
        let rendererSize = CGSize(width: 800, height: 600)
        let imageSize = CGSize(width: 800, height: 600)

        let container = CGSize(width: 500, height: 900)
        guard let context = CoordinateContext(
            rendererSize: rendererSize,
            imageSize: imageSize,
            containerSize: container
        ) else {
            XCTFail("Expected coordinate context")
            return
        }

        XCTAssertEqual(context.displayRect.minX, 0, accuracy: 0.01)
        XCTAssertEqual(context.displayRect.minY, 0, accuracy: 0.01)
        XCTAssertEqual(context.displayRect.width, container.width, accuracy: 0.01)
        XCTAssertEqual(context.displayRect.height, 375, accuracy: 0.01)
    }

    func testAxisHitTestMapsTickAndLabelRectsToCorrectAxis() {
        let payload = WorkbenchPlotPayload(
            workflowID: "test",
            workflowDisplayName: "WF",
            title: "Title",
            axisMapping: WorkbenchAxisMapping(xField: "Field (T)", yField: "R (Ohm)"),
            series: [WorkbenchPlotSeries(label: "A", x: [0, 10], y: [-5, 5])]
        )
        let layout = WorkbenchPlotLayout.compute(
            options: .init(),
            payload: payload,
            legendPoint: nil,
            showTitle: false
        )
        let fitted = CGRect(x: 0, y: 0, width: layout.rendererSize.width, height: layout.rendererSize.height)
        let context = CoordinateContext(rendererSize: layout.rendererSize, displayRect: fitted)

        let xLabelPoint = context.rendererToScreen(CGPoint(x: layout.xLabelHitRect.midX, y: layout.xLabelHitRect.midY))
        let xTickPoint = context.rendererToScreen(CGPoint(x: layout.xTickHitRect.midX, y: layout.xTickHitRect.midY))
        let yLabelPoint = context.rendererToScreen(CGPoint(x: layout.yLabelHitRect.midX, y: layout.yLabelHitRect.midY))
        let yTickPoint = context.rendererToScreen(CGPoint(x: layout.yTickHitRect.midX, y: layout.yTickHitRect.midY))
        let geo = layout.axisHitGeometry

        XCTAssertEqual(geo.hitTest(location: xLabelPoint, coordinateContext: context), .xAxis)
        XCTAssertEqual(geo.hitTest(location: xTickPoint, coordinateContext: context), .xAxis)
        XCTAssertEqual(geo.hitTest(location: yLabelPoint, coordinateContext: context), .yAxis)
        XCTAssertEqual(geo.hitTest(location: yTickPoint, coordinateContext: context), .yAxis)

        let plotCenter = context.rendererToScreen(CGPoint(x: layout.plotRect.midX, y: layout.plotRect.midY))
        XCTAssertNil(geo.hitTest(location: plotCenter, coordinateContext: context))
        XCTAssertNil(geo.hitTest(location: CGPoint(x: -10, y: -10), coordinateContext: context))
    }

    func testAxisHitTestRespectsScaledDisplayRectAndUnionBounds() {
        let payload = WorkbenchPlotPayload(
            workflowID: "test",
            workflowDisplayName: "WF",
            title: "Title",
            axisMapping: WorkbenchAxisMapping(xField: "Field (T)", yField: "R (Ohm)"),
            series: [WorkbenchPlotSeries(label: "A", x: [0, 1], y: [0, 1])]
        )
        let layout = WorkbenchPlotLayout.compute(
            options: .init(),
            payload: payload,
            legendPoint: nil,
            showTitle: false
        )
        let scaled = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = CoordinateContext(rendererSize: layout.rendererSize, displayRect: scaled)
        let geo = layout.axisHitGeometry

        let xPoint = context.rendererToScreen(CGPoint(x: layout.xLabelHitRect.midX, y: layout.xLabelHitRect.midY))
        let yPoint = context.rendererToScreen(CGPoint(x: layout.yTickHitRect.midX, y: layout.yTickHitRect.midY))
        XCTAssertEqual(geo.hitTest(location: xPoint, coordinateContext: context), .xAxis)
        XCTAssertEqual(geo.hitTest(location: yPoint, coordinateContext: context), .yAxis)

        let xUnion = geo.rect(for: .xAxis)
        let yUnion = geo.rect(for: .yAxis)
        XCTAssertTrue(xUnion.contains(CGPoint(x: layout.xTickHitRect.midX, y: layout.xTickHitRect.midY)))
        XCTAssertTrue(xUnion.contains(CGPoint(x: layout.xLabelHitRect.midX, y: layout.xLabelHitRect.midY)))
        XCTAssertTrue(yUnion.contains(CGPoint(x: layout.yTickHitRect.midX, y: layout.yTickHitRect.midY)))
        XCTAssertTrue(yUnion.contains(CGPoint(x: layout.yLabelHitRect.midX, y: layout.yLabelHitRect.midY)))
    }

    func testDualAxisHitRectsCoverLabelsAndTicksWithoutOverlap() {
        let payload = DualAxisPlotPayload(
            workflowID: "3omega",
            workflowDisplayName: "3ω",
            title: "Temp Dep",
            xLabel: "T (K)",
            leftYLabel: "Left",
            rightYLabel: "Right",
            leftSeries: [DualAxisPlotSeries(label: "L", x: [10, 300], y: [1, 5])],
            rightSeries: [DualAxisPlotSeries(label: "R", x: [10, 300], y: [10, 50])]
        )
        let layout = DualAxisPlotLayout.compute(payload: payload)
        let xRect = layout.xAxisHitRect
        let leftRect = layout.leftYAxisHitRect
        let rightRect = layout.rightYAxisHitRect

        XCTAssertFalse(xRect.isEmpty)
        XCTAssertFalse(leftRect.isEmpty)
        XCTAssertFalse(rightRect.isEmpty)

        XCTAssertFalse(xRect.intersects(leftRect))
        XCTAssertFalse(xRect.intersects(rightRect))
        XCTAssertFalse(leftRect.intersects(rightRect))

        XCTAssertTrue(xRect.contains(layout.xLabelCenter))
        XCTAssertTrue(leftRect.contains(layout.leftYLabelCenter))
        XCTAssertTrue(rightRect.contains(layout.rightYLabelCenter))

        let scaled = CGRect(x: 0, y: 0, width: 450, height: 300)
        let context = CoordinateContext(rendererSize: layout.rendererSize, displayRect: scaled)
        let geo = layout.axisHitGeometry

        XCTAssertEqual(geo.hitTest(location: context.rendererToScreen(layout.xLabelCenter), coordinateContext: context), .xAxis)
        XCTAssertEqual(geo.hitTest(location: context.rendererToScreen(layout.leftYLabelCenter), coordinateContext: context), .leftYAxis)
        XCTAssertEqual(geo.hitTest(location: context.rendererToScreen(layout.rightYLabelCenter), coordinateContext: context), .rightYAxis)
        XCTAssertNil(geo.hitTest(location: context.rendererToScreen(CGPoint(x: layout.plotRect.midX, y: layout.plotRect.midY)), coordinateContext: context))
    }

    func testHeatmapHitRectsPresentForRSMAndAbsentForAFM() {
        let grid = HeatmapGrid(
            xValues: [0, 1, 2],
            yValues: [0, 1, 2],
            zMatrix: [[1, 2, 3], [4, 5, 6], [7, 8, 9]]
        )
        let rsmPayload = HeatmapPlotPayload(
            workflowID: "rsm",
            title: "RSM",
            xLabel: "Qx",
            yLabel: "Qz",
            zLabel: "I",
            grid: grid,
            hideSpatialAxes: false
        )
        let rsmLayout = HeatmapPlotLayout.compute(payload: rsmPayload)
        guard let geo = rsmLayout.axisHitGeometry else {
            XCTFail("Expected RSM HeatmapPlotLayout to expose axisHitGeometry")
            return
        }
        XCTAssertFalse(rsmLayout.xAxisHitRect.intersects(rsmLayout.yAxisHitRect))
        XCTAssertTrue(rsmLayout.xAxisHitRect.contains(rsmLayout.xLabelCenter))
        XCTAssertTrue(rsmLayout.yAxisHitRect.contains(rsmLayout.yLabelCenter))

        let context = CoordinateContext(
            rendererSize: rsmLayout.rendererSize,
            displayRect: CGRect(x: 0, y: 0, width: rsmLayout.rendererSize.width, height: rsmLayout.rendererSize.height)
        )
        XCTAssertEqual(geo.hitTest(location: context.rendererToScreen(rsmLayout.xLabelCenter), coordinateContext: context), .xAxis)
        XCTAssertEqual(geo.hitTest(location: context.rendererToScreen(rsmLayout.yLabelCenter), coordinateContext: context), .yAxis)
        XCTAssertNil(geo.hitTest(location: context.rendererToScreen(CGPoint(x: rsmLayout.gridRect.midX, y: rsmLayout.gridRect.midY)), coordinateContext: context))

        let afmPayload = HeatmapPlotPayload(
            workflowID: "afm",
            title: "AFM",
            xLabel: "",
            yLabel: "",
            zLabel: "nm",
            grid: grid,
            hideSpatialAxes: true
        )
        let afmLayout = HeatmapPlotLayout.compute(payload: afmPayload)
        XCTAssertNil(afmLayout.axisHitGeometry)
        XCTAssertEqual(afmLayout.xAxisHitRect, .zero)
        XCTAssertEqual(afmLayout.yAxisHitRect, .zero)
    }

    @MainActor
    func testSingleAxisResetClearsOnlyTargetAxis() {
        let dual = DualAxisAxisRangeOverride(
            xMin: 0, xMax: 100,
            leftYMin: 1, leftYMax: 5,
            rightYMin: 10, rightYMax: 50
        )
        let afterX = dualAxisRangeOverrideByResetting(dual, axis: .x)
        XCTAssertNil(afterX?.xMin)
        XCTAssertNil(afterX?.xMax)
        XCTAssertEqual(afterX?.leftYMin, 1)
        XCTAssertEqual(afterX?.rightYMax, 50)

        let afterLeft = dualAxisRangeOverrideByResetting(afterX, axis: .leftY)
        XCTAssertNil(afterLeft?.leftYMin)
        XCTAssertEqual(afterLeft?.rightYMin, 10)
        XCTAssertNil(dualAxisRangeOverrideByResetting(afterLeft, axis: .rightY))

        let manager = TabRenderManager(defaultTab: "tab1")
        XCTAssertTrue(manager.updateAxisBound(.xMin, value: 0))
        XCTAssertTrue(manager.updateAxisBound(.xMax, value: 10))
        XCTAssertTrue(manager.updateAxisBound(.yMin, value: -5))
        XCTAssertTrue(manager.updateAxisBound(.yMax, value: 5))
        XCTAssertTrue(manager.resetAxisRangeOverride(for: .x))
        XCTAssertNil(manager.activeState.axisRangeOverride?.xMin)
        XCTAssertNil(manager.activeState.axisRangeOverride?.xMax)
        XCTAssertEqual(manager.activeState.axisRangeOverride?.yMin, -5)
        XCTAssertEqual(manager.activeState.axisRangeOverride?.yMax, 5)
        XCTAssertFalse(manager.resetAxisRangeOverride(for: .x))
        XCTAssertTrue(manager.resetAxisRangeOverride(for: .y))
        XCTAssertNil(manager.activeState.axisRangeOverride)
    }
}
