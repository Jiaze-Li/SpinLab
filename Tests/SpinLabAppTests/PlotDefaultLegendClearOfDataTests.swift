import XCTest
@testable import SpinLabApp

/// #663: the default legend position never hides a data point or curve; a position the user
/// chose (dragged point or anchor) is never moved. Rule: `PlotLegendPlacement`.
final class PlotDefaultLegendClearOfDataTests: XCTestCase {
    private let opts = WorkbenchChartRenderer.Options()

    private func payload(_ series: [WorkbenchPlotSeries], style: [String: String] = [:]) -> WorkbenchPlotPayload {
        WorkbenchPlotPayload(
            workflowID: "test", workflowDisplayName: "Test", title: "T",
            axisMapping: WorkbenchAxisMapping(xField: "Ψ (deg)", yField: "R"),
            series: series, styleParams: style
        )
    }

    private func line(_ label: String, _ x: [Double], _ y: [Double], mode: SeriesRenderMode = .line) -> WorkbenchPlotSeries {
        WorkbenchPlotSeries(label: label, x: x, y: y, sourceRef: "/tmp/\(label)", sampleID: label, renderMode: mode)
    }

    /// Number of data vertices and line-segment midpoints inside the legend box.
    private func covered(_ layout: WorkbenchPlotLayout, _ p: WorkbenchPlotPayload) -> Int {
        guard let box = layout.legendBoxRect else { return 0 }
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(
                x: layout.plotRect.minX + CGFloat((x - layout.axisXMin) / (layout.axisXMax - layout.axisXMin)) * layout.plotRect.width,
                y: layout.plotRect.minY + CGFloat((y - layout.axisYMin) / (layout.axisYMax - layout.axisYMin)) * layout.plotRect.height)
        }
        var n = 0
        for s in p.series {
            for k in 0..<s.x.count {
                if box.contains(pt(s.x[k], s.y[k])) { n += 1 }
                if s.renderMode != .scatter, k > 0 {
                    let a = pt(s.x[k - 1], s.y[k - 1]), b = pt(s.x[k], s.y[k])
                    // sample along the segment
                    for t in stride(from: 0.0, through: 1.0, by: 0.05)
                    where box.contains(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) { n += 1; break }
                }
            }
        }
        return n
    }

    // Acceptance 1: the #663 case — two devices, the maximum is the last point (30°), top right.
    func testDefaultLegendDoesNotHideMaximumPoint() {
        let xs = [0.0, 10, 20, 30]
        let p = payload([line("Device A", xs, [1, 2, 3, 4], mode: .scatter),
                         line("Device B", xs, [0.5, 1, 2, 9], mode: .scatter)])
        let layout = WorkbenchPlotLayout.compute(options: opts, payload: p, legendPoint: nil)
        XCTAssertEqual(covered(layout, p), 0)
        // The same data with the legend forced to top-right does hide it (fixture check).
        let forced = WorkbenchPlotLayout.compute(options: opts, payload: payload(p.series, style: ["legendAnchor": "top-right"]), legendPoint: nil)
        XCTAssertGreaterThan(covered(forced, p), 0)
    }

    // Acceptance 2: curves fill every corner; headroom keeps all of them visible.
    func testLoopOverlayFillingAllCornersKeepsEveryCurveVisible() {
        let xs = stride(from: -1.0, through: 1.0, by: 0.05).map { $0 }
        let up = xs.map { tanh(6 * $0) }
        let down = xs.map { tanh(6 * ($0 - 0.15)) }
        let p = payload([line("up 2 K", xs, up), line("down 2 K", xs.reversed(), down.reversed()),
                         line("up 300 K", xs, up.map { $0 * 0.9 }), line("down 300 K", xs, down.map { $0 * 0.9 })])
        let layout = WorkbenchPlotLayout.compute(options: opts, payload: p, legendPoint: nil)
        XCTAssertEqual(covered(layout, p), 0)
        let box = layout.legendBoxRect!
        XCTAssertTrue(layout.plotRect.insetBy(dx: -0.5, dy: -0.5).contains(box), "legend stays readable inside the plot")
        XCTAssertGreaterThan(layout.axisYMax, 1.05 + 0.0001, "headroom was added above the data")
        XCTAssertLessThan(box.height, layout.plotRect.height * 0.5)
    }

    // Free corner: nothing moves compared with the plain top-right default.
    func testClearTopRightKeepsTopRightAndRange() {
        let p = payload([line("A", [0, 0.5, 1, 0.5], [0.5, 0, 0.5, 1], mode: .scatter)])
        let defaultLayout = WorkbenchPlotLayout.compute(options: opts, payload: p, legendPoint: nil)
        let explicit = WorkbenchPlotLayout.compute(options: opts, payload: payload(p.series, style: ["legendAnchor": "top-right"]), legendPoint: nil)
        XCTAssertEqual(defaultLayout.legendBoxRect, explicit.legendBoxRect)
        XCTAssertEqual(defaultLayout.axisYMax, explicit.axisYMax)
    }

    // Acceptance 3: a chosen anchor or dragged point is never moved.
    func testChosenAnchorAndDraggedPointAreNeverMoved() {
        let xs = stride(from: 0.0, through: 1.0, by: 0.05).map { $0 }
        let series = [line("s", xs, xs.map { $0 }), line("t", xs, xs.map { 1 - $0 })]
        let anchored = WorkbenchPlotLayout.compute(options: opts, payload: payload(series, style: ["legendAnchor": "top-right"]), legendPoint: nil)
        XCTAssertGreaterThan(covered(anchored, payload(series)), 0, "fixture: top-right is blocked")
        XCTAssertEqual(anchored.axisYMax, PlotAxisBounds.resolve(payload: payload(series), options: opts).yMax, "range untouched")
        let anchorBox = anchored.legendBoxRect!
        XCTAssertEqual(anchorBox.maxX, anchored.plotRect.maxX, accuracy: 0.5)

        let dragged = WorkbenchPlotLayout.compute(options: opts, payload: payload(series), legendPoint: CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(dragged.axisYMax, PlotAxisBounds.resolve(payload: payload(series), options: opts).yMax)
    }

    // A fixed upper bound is the user's choice: no headroom, legend stays put at the least-covered corner.
    func testFixedUpperBoundIsNotChanged() {
        let xs = stride(from: -1.0, through: 1.0, by: 0.05).map { $0 }
        let p = payload([line("up", xs, xs.map { tanh(6 * $0) }), line("dn", xs, xs.map { -tanh(6 * $0) })])
        var o = opts; o.fixedYMax = 1.2
        let layout = WorkbenchPlotLayout.compute(options: o, payload: p, legendPoint: nil)
        XCTAssertEqual(layout.axisYMax, 1.2)
    }

    func testSegmentIntersection() {
        let r = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertTrue(PlotLegendPlacement.segmentIntersects(CGPoint(x: -5, y: 5), CGPoint(x: 15, y: 5), r))
        XCTAssertFalse(PlotLegendPlacement.segmentIntersects(CGPoint(x: -5, y: 20), CGPoint(x: 15, y: 20), r))
        XCTAssertFalse(PlotLegendPlacement.segmentIntersects(CGPoint(x: 11, y: 0), CGPoint(x: 11, y: 10), r))
    }
}
