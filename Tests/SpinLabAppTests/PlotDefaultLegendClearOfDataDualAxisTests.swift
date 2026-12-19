import XCTest
import CoreText
@testable import SpinLabApp

/// #663 on the dual-axis path (3ω temperature dependence): the same `PlotLegendPlacement` rule
/// keeps the default legend clear of the curves of both axes; a chosen position never moves.
final class PlotDefaultLegendClearOfDataDualAxisTests: XCTestCase {
    private func payload(
        left: [DualAxisPlotSeries], right: [DualAxisPlotSeries], style: [String: String] = [:]
    ) -> DualAxisPlotPayload {
        DualAxisPlotPayload(
            workflowID: "test", workflowDisplayName: "3w", title: "T", xLabel: "T (K)",
            leftYLabel: "L", rightYLabel: "R", leftSeries: left, rightSeries: right, styleParams: style
        )
    }

    private func s(_ label: String, _ x: [Double], _ y: [Double], _ mode: SeriesRenderMode = .lineAndScatter) -> DualAxisPlotSeries {
        DualAxisPlotSeries(label: label, x: x, y: y, renderMode: mode)
    }

    /// Data vertices and segment samples of both axes that fall inside the legend box.
    private func covered(_ layout: DualAxisPlotLayout, _ p: DualAxisPlotPayload) -> Int {
        guard let box = layout.legendBoxRect else { return 0 }
        func pt(_ x: Double, _ y: Double, _ lo: Double, _ hi: Double) -> CGPoint {
            CGPoint(
                x: layout.plotRect.minX + CGFloat((x - layout.axisXMin) / (layout.axisXMax - layout.axisXMin)) * layout.plotRect.width,
                y: layout.plotRect.minY + CGFloat((y - lo) / (hi - lo)) * layout.plotRect.height)
        }
        var n = 0
        let sets = [(p.leftSeries, layout.axisLeftYMin, layout.axisLeftYMax),
                    (p.rightSeries, layout.axisRightYMin, layout.axisRightYMax)]
        for (series, lo, hi) in sets {
            for ser in series {
                for k in 0..<ser.x.count {
                    let b = pt(ser.x[k], ser.y[k], lo, hi)
                    if box.contains(b) { n += 1 }
                    if k > 0 {
                        let a = pt(ser.x[k - 1], ser.y[k - 1], lo, hi)
                        for t in stride(from: 0.0, through: 1.0, by: 0.05)
                        where box.contains(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) { n += 1; break }
                    }
                }
            }
        }
        return n
    }

    private let xs = stride(from: 2.0, through: 300.0, by: 14.0).map { $0 }

    // Both curves peak at the right end (top right), as in a 3ω T dependence.
    private var risingPayload: DualAxisPlotPayload {
        payload(left: [s("E_AHE/E_3w", xs, xs.map { $0 / 300 })],
                right: [s("sigma_xx", xs, xs.map { 5 + $0 / 60 })])
    }

    func testDefaultLegendClearOfBothAxes() {
        let p = risingPayload
        let layout = DualAxisPlotLayout.compute(payload: p)
        XCTAssertEqual(covered(layout, p), 0)
        // Fixture check: forced to the old top-right position the legend does hide data.
        let forced = DualAxisPlotLayout.compute(payload: payload(left: p.leftSeries, right: p.rightSeries, style: ["legendAnchor": "top-right"]))
        XCTAssertGreaterThan(covered(forced, p), 0)
    }

    // Curves of both axes fill every corner: headroom keeps them visible, legend stays inside.
    func testAllCornersBlockedGetsHeadroomOnBothAxes() {
        let wave = xs.map { sin($0 / 20) }
        let p = payload(left: [s("A", xs, wave), s("B", xs, wave.map { -$0 })],
                        right: [s("C", xs, wave.map { $0 * 3 + 1 })])
        let layout = DualAxisPlotLayout.compute(payload: p)
        XCTAssertEqual(covered(layout, p), 0)
        XCTAssertTrue(layout.plotRect.insetBy(dx: -0.5, dy: -0.5).contains(layout.legendBoxRect!))
        XCTAssertGreaterThan(layout.axisLeftYMax, 1.0)
        XCTAssertGreaterThan(layout.axisRightYMax, 4.0)
    }

    func testFixedUpperBoundIsNotChanged() {
        let wave = xs.map { sin($0 / 20) }
        let p = payload(left: [s("A", xs, wave), s("B", xs, wave.map { -$0 })], right: [s("C", xs, wave)])
        var state = DualAxisDisplayStateSnapshot.default
        state.axisRangeOverride = DualAxisAxisRangeOverride(leftYMax: 1.0)
        let layout = DualAxisPlotLayout.compute(payload: p, displayState: state)
        XCTAssertEqual(layout.axisLeftYMax, 1.0)
    }

    func testChosenPositionsAreNeverMoved() {
        let p = risingPayload
        let top = DualAxisPlotLayout.compute(payload: payload(left: p.leftSeries, right: p.rightSeries, style: ["legendAnchor": "top-right"]))
        let plain = DualAxisPlotLayout.compute(payload: p)
        XCTAssertNotEqual(top.legendBoxRect, plain.legendBoxRect)
        let dragged = DualAxisPlotLayout.compute(payload: p, legendPoint: CGPoint(x: 0.7, y: 0.8))
        let draggedAgain = DualAxisPlotLayout.compute(payload: p, legendPoint: CGPoint(x: 0.7, y: 0.8))
        XCTAssertEqual(dragged.legendBoxRect, draggedAgain.legendBoxRect)
        XCTAssertEqual(dragged.axisLeftYMax, top.axisLeftYMax)
    }

    func testFreeTopRightKeepsRangeUnchanged() {
        let p = payload(left: [s("A", [0, 1, 2, 3], [1, 0, 0, 0], .scatter)], right: [s("B", [0, 1, 2, 3], [0, 1, 0, 0], .scatter)])
        let layout = DualAxisPlotLayout.compute(payload: p)
        XCTAssertEqual(layout.axisLeftYMax, 1.0)
        XCTAssertEqual(layout.axisRightYMax, 1.0)
        XCTAssertEqual(covered(layout, p), 0)
    }

    // F-88598: the legend box is measured from the text the renderer draws ("E_AHE/E_3w" is plain
    // text, not markup), so the label ends inside the box and the placement tests that very box.
    func testLegendLabelsEndInsideTheBox() {
        let curved = payload(
            left: [s("E_AHE/E_3w", xs, xs.map { 0.2 + 0.8 * exp(-pow(($0 - 220) / 60, 2)) + 0.05 * sin($0 / 15) })],
            right: [s("sigma_xx (S/m)", xs, xs.map { 9 - 6 * tanh(($0 - 120) / 70) + 0.3 * cos($0 / 11) })])
        let layout = DualAxisPlotLayout.compute(payload: curved)
        let box = layout.legendBoxRect!
        let style = WorkbenchChartStyle()
        for label in ["E_AHE/E_3w", "sigma_xx (S/m)"] {
            let drawn = CTLineGetBoundsWithOptions(
                DualAxisPlotLayout.legendLabelLine(label, size: style.legendFontSize, color: PlotTextPolicy.black, style: style), []
            ).width
            // hPad + symbol + gap before the label, hPad after it.
            XCTAssertGreaterThanOrEqual(box.width, 8 + 22 + 6 + drawn + 8 - 0.01, label)
        }
        XCTAssertEqual(covered(layout, curved), 0)
        XCTAssertTrue(layout.plotRect.insetBy(dx: -0.5, dy: -0.5).contains(box))
    }
}
