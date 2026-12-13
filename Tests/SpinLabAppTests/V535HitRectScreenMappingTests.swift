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

        XCTAssertEqual(layout.hitTestAxis(location: xLabelPoint, coordinateContext: context), .xAxis)
        XCTAssertEqual(layout.hitTestAxis(location: xTickPoint, coordinateContext: context), .xAxis)
        XCTAssertEqual(layout.hitTestAxis(location: yLabelPoint, coordinateContext: context), .yAxis)
        XCTAssertEqual(layout.hitTestAxis(location: yTickPoint, coordinateContext: context), .yAxis)

        let plotCenter = context.rendererToScreen(CGPoint(x: layout.plotRect.midX, y: layout.plotRect.midY))
        XCTAssertNil(layout.hitTestAxis(location: plotCenter, coordinateContext: context))
        XCTAssertNil(layout.hitTestAxis(location: CGPoint(x: -10, y: -10), coordinateContext: context))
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

        let xPoint = context.rendererToScreen(CGPoint(x: layout.xLabelHitRect.midX, y: layout.xLabelHitRect.midY))
        let yPoint = context.rendererToScreen(CGPoint(x: layout.yTickHitRect.midX, y: layout.yTickHitRect.midY))
        XCTAssertEqual(layout.hitTestAxis(location: xPoint, coordinateContext: context), .xAxis)
        XCTAssertEqual(layout.hitTestAxis(location: yPoint, coordinateContext: context), .yAxis)

        let xUnion = layout.axisHitRect(for: .xAxis)
        let yUnion = layout.axisHitRect(for: .yAxis)
        XCTAssertTrue(xUnion.contains(CGPoint(x: layout.xTickHitRect.midX, y: layout.xTickHitRect.midY)))
        XCTAssertTrue(xUnion.contains(CGPoint(x: layout.xLabelHitRect.midX, y: layout.xLabelHitRect.midY)))
        XCTAssertTrue(yUnion.contains(CGPoint(x: layout.yTickHitRect.midX, y: layout.yTickHitRect.midY)))
        XCTAssertTrue(yUnion.contains(CGPoint(x: layout.yLabelHitRect.midX, y: layout.yLabelHitRect.midY)))
    }
}
