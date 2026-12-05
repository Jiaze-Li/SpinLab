import XCTest
@testable import SpinLabApp

/// Tests for the final-box-clamp applied in WorkbenchPlotLayout.computeLegendRows().
///
/// Invariants:
///   1. legendBoxRect is fully inside plotRect for every anchor and for any stored legendPoint.
///   2. A zero-drag canvas previewRect equals the screen projection of legendBoxRect,
///      for anchor placement and for saved free positions near an edge.
final class V7110LegendFinalBoxClampTests: XCTestCase {

    private let opts   = WorkbenchChartRenderer.Options()
    private let fitted = CGRect(x: 40, y: 20, width: 640, height: 480)

    private func makeLayout(labels: [String], legendPoint: CGPoint? = nil, anchor: String = "top-right") -> WorkbenchPlotLayout {
        let series = labels.enumerated().map { i, label in
            WorkbenchPlotSeries(label: label, x: [0.0, 1.0], y: [Double(i), Double(i + 1)],
                                sourceRef: "/tmp/s\(i).csv", sampleID: "s\(i)")
        }
        let payload = WorkbenchPlotPayload(
            workflowID: "test", workflowDisplayName: "Test", title: "T",
            axisMapping: WorkbenchAxisMapping(xField: "x", yField: "y"),
            series: series,
            styleParams: ["legendAnchor": anchor]
        )
        return WorkbenchPlotLayout.compute(options: opts, payload: payload, legendPoint: legendPoint)
    }

    // MARK: - 1. legendBoxRect stays inside plotRect

    func testLegendBoxRect_staysInsidePlotRect_forAnchorsAndStoredPoints() {
        let two = ["Series A", "Series B"]
        var cases: [(name: String, layout: WorkbenchPlotLayout)] = ["top-right", "top-left", "bottom-right", "bottom-left"]
            .map { ($0, makeLayout(labels: two, anchor: $0)) }
        cases.append(("point (1,1)", makeLayout(labels: two, legendPoint: CGPoint(x: 1, y: 1))))
        cases.append(("point (0,0)", makeLayout(labels: two, legendPoint: CGPoint(x: 0, y: 0))))
        cases.append(("point (0.98,0.98)", makeLayout(labels: ["Alpha", "Beta", "Gamma"], legendPoint: CGPoint(x: 0.98, y: 0.98))))

        for (name, layout) in cases {
            let pr = layout.plotRect
            guard let box = layout.legendBoxRect else { XCTFail("\(name): legendBoxRect nil"); continue }
            XCTAssertGreaterThanOrEqual(box.minX, pr.minX - 0.5, "\(name): minX")
            XCTAssertLessThanOrEqual(box.maxX, pr.maxX + 0.5, "\(name): maxX")
            XCTAssertGreaterThanOrEqual(box.minY, pr.minY - 0.5, "\(name): minY")
            XCTAssertLessThanOrEqual(box.maxY, pr.maxY + 0.5, "\(name): maxY")
        }
    }

    // MARK: - 2. Zero-drag previewRect equals legendBoxRect screen projection

    func testZeroDragPreview_equalsLegendBoxScreenRect() {
        let cases: [(name: String, layout: WorkbenchPlotLayout)] = [
            ("top-right anchor", makeLayout(labels: ["Series A"])),
            ("point (0.95,0.95)", makeLayout(labels: ["Series A"], legendPoint: CGPoint(x: 0.95, y: 0.95))),
            ("point (0.98,0.98)", makeLayout(labels: ["Alpha", "Beta", "Gamma"], legendPoint: CGPoint(x: 0.98, y: 0.98))),
        ]

        for (name, layout) in cases {
            let canvas = WorkbenchPlotCanvas(exportArtifacts: .empty, layout: layout)
            guard let cgBox = layout.legendBoxRect else { XCTFail("\(name): legendBoxRect nil"); continue }
            let originCG = canvas.currentLegendOriginCG()
            let rSz = layout.rendererSize
            let originScreen = CGPoint(
                x: fitted.minX + originCG.x / rSz.width * fitted.width,
                y: fitted.minY + (rSz.height - originCG.y) / rSz.height * fitted.height
            )

            guard let step = canvas.legendDragStep(
                start: originScreen, current: originScreen,
                fittedRect: fitted,
                existingGrabOffset: .zero
            ) else { XCTFail("\(name): legendDragStep returned nil"); continue }

            let expected = WorkbenchPlotLayout.cgToScreen(
                cgBox, fittedIn: fitted,
                rendererWidth: rSz.width, rendererHeight: rSz.height
            )
            XCTAssertEqual(step.previewRect.minX, expected.minX, accuracy: 1.0, "\(name): minX")
            XCTAssertEqual(step.previewRect.minY, expected.minY, accuracy: 1.0, "\(name): minY")
            XCTAssertEqual(step.previewRect.maxX, expected.maxX, accuracy: 1.0, "\(name): maxX")
            XCTAssertEqual(step.previewRect.maxY, expected.maxY, accuracy: 1.0, "\(name): maxY")
        }
    }
}
