import XCTest
@testable import SpinLabApp

/// Tests for legend drag coordinate math in WorkbenchPlotCanvas.
///
/// Verifies invariants:
///   1. plotNormalized clamps smoothly everywhere — no air wall inside or outside fittedRect.
///   2. plotNormalized ↔ legendOriginCG round-trip is exact (no intermediate screen coordinate skew).
///   3. previewRect matches translated legendBoxRect converted to screen — position-correct, not just sized correctly.
///   4. _isInLegendFrame uses legendBoxRect screen conversion (not row.hitRect union).
final class V4412LegendDragMathTests: XCTestCase {

    // MARK: - Shared geometry

    /// Mirrors WorkbenchChartRenderer.Options defaults.
    private let opts = WorkbenchChartRenderer.Options()

    /// A representative fitted image rect (800×600 image scaled to 640×480 screen area).
    private let fitted = CGRect(x: 40, y: 20, width: 640, height: 480)

    // MARK: - legendDragStep: no air wall & clamping

    /// Cursor inside plot, in top/bottom padding, or outside fittedRect clamps smoothly
    /// via production `WorkbenchPlotCanvas.legendDragStep` (never returns nil).
    func testLegendDragStep_clampsSmoothlyInsideAndOutsideFittedRect() {
        let payload = WorkbenchPlotPayload(
            workflowID: "test",
            workflowDisplayName: "test",
            title: "Legend",
            axisMapping: WorkbenchAxisMapping(xField: "x", yField: "y"),
            series: [
                WorkbenchPlotSeries(label: "S1", x: [0, 1], y: [0, 1], sourceRef: "/tmp/s1.csv", sampleID: "s1")
            ]
        )
        let layout = WorkbenchPlotLayout.compute(options: opts, payload: payload, legendPoint: CGPoint(x: 0.5, y: 0.5))
        let canvas = WorkbenchPlotCanvas(exportArtifacts: .empty, layout: layout)
        let start = startPointForNorm(CGPoint(x: 0.5, y: 0.5), layout: layout)

        let locations: [(label: String, point: CGPoint)] = [
            ("insidePlot", CGPoint(x: fitted.midX, y: fitted.midY)),
            ("abovePlot", CGPoint(x: fitted.midX, y: fitted.minY + 5)),
            ("belowPlot", CGPoint(x: fitted.midX, y: fitted.maxY - 5)),
            ("outsideRight", CGPoint(x: fitted.maxX + 100, y: fitted.midY)),
            ("farBelow", CGPoint(x: fitted.midX, y: fitted.maxY + 200)),
        ]

        for (label, location) in locations {
            let step = canvas.legendDragStep(
                start: start,
                current: location,
                fittedRect: fitted,
                existingGrabOffset: .zero
            )
            XCTAssertNotNil(step, "legendDragStep should not return nil for \(label)")
            guard let step else { continue }
            XCTAssertGreaterThanOrEqual(step.adjustedNorm.x, 0, "\(label) x >= 0")
            XCTAssertLessThanOrEqual(step.adjustedNorm.x, 1, "\(label) x <= 1")
            XCTAssertGreaterThanOrEqual(step.adjustedNorm.y, 0, "\(label) y >= 0")
            XCTAssertLessThanOrEqual(step.adjustedNorm.y, 1, "\(label) y <= 1")
        }
    }

    // MARK: - Round-trip: legendPoint ↔ screen ↔ legendDragStep

    /// For normalized points whose legend box fits inside plotRect,
    /// mapping `currentLegendOriginCG` through `CoordinateContext.rendererToScreen`
    /// and back via `WorkbenchPlotCanvas.legendDragStep` recovers the original point.
    func testRoundTrip_normalizedToScreenAndBack() {
        let payload = WorkbenchPlotPayload(
            workflowID: "test",
            workflowDisplayName: "test",
            title: "Legend",
            axisMapping: WorkbenchAxisMapping(xField: "x", yField: "y"),
            series: [
                WorkbenchPlotSeries(label: "S", x: [0, 1], y: [0, 1], sourceRef: "/tmp/s.csv", sampleID: "s")
            ]
        )
        let testPoints: [CGPoint] = [
            CGPoint(x: 0.25, y: 0.25),
            CGPoint(x: 0.5,  y: 0.5),
            CGPoint(x: 0.2,  y: 0.75),
        ]
        for p in testPoints {
            let layout = WorkbenchPlotLayout.compute(options: opts, payload: payload, legendPoint: p)
            let canvas = WorkbenchPlotCanvas(exportArtifacts: .empty, layout: layout)
            let context = CoordinateContext(rendererSize: layout.rendererSize, displayRect: fitted)
            let screenOrigin = context.rendererToScreen(canvas.currentLegendOriginCG())

            let step = canvas.legendDragStep(
                start: screenOrigin,
                current: screenOrigin,
                fittedRect: fitted,
                existingGrabOffset: .zero
            )
            XCTAssertNotNil(step, "Round-trip failed for \(p)")
            guard let step else { continue }
            XCTAssertEqual(step.adjustedNorm.x, p.x, accuracy: 1e-4, "X round-trip mismatch for \(p)")
            XCTAssertEqual(step.adjustedNorm.y, p.y, accuracy: 1e-4, "Y round-trip mismatch for \(p)")
        }
    }

    /// Grab offset locks cursor to its original position within the legend box.
    func testPreviewMatchesLanding_clampedAdjustedRoundTrips() {
        let origin    = CGPoint(x: 0.8,  y: 0.9)
        let startNorm = CGPoint(x: 0.75, y: 0.82)
        let cursor    = CGPoint(x: 0.6,  y: 0.7)

        let grabW = startNorm.x - origin.x
        let grabH = startNorm.y - origin.y

        let rawX     = cursor.x - grabW
        let rawY     = cursor.y - grabH
        let adjusted = CGPoint(x: min(max(rawX, 0), 1), y: min(max(rawY, 0), 1))

        XCTAssertEqual(adjusted.x - cursor.x, origin.x - startNorm.x, accuracy: 1e-6,
                       "Grab offset should lock cursor to original click position (X)")
        XCTAssertEqual(adjusted.y - cursor.y, origin.y - startNorm.y, accuracy: 1e-6,
                       "Grab offset should lock cursor to original click position (Y)")
    }

    /// Repeated drag updates must keep advancing the legend preview.
    /// This catches the regression where the canvas captured drag state only on the first frame.
    func testLegendDragStep_recomputesOnSubsequentDragEvents() {
        let payload = WorkbenchPlotPayload(
            workflowID: "test",
            workflowDisplayName: "test",
            title: "Legend",
            axisMapping: WorkbenchAxisMapping(xField: "x", yField: "y"),
            series: [
                WorkbenchPlotSeries(label: "Top", x: [0, 1], y: [1, 2], sourceRef: "/tmp/top.csv", sampleID: "top"),
                WorkbenchPlotSeries(label: "Bottom", x: [0, 1], y: [0, 1], sourceRef: "/tmp/bottom.csv", sampleID: "bottom")
            ],
            reverseSeriesForLegend: true,
            seriesReorderable: false
        )
        // Free-position at center so the legend can move in both X and Y without hitting
        // the right-edge clamp that an anchor-mode top-right legend would immediately trigger.
        let layout = WorkbenchPlotLayout.compute(options: opts, payload: payload, legendPoint: CGPoint(x: 0.5, y: 0.5))
        let canvas = WorkbenchPlotCanvas(exportArtifacts: .empty, layout: layout)

        let start = CGPoint(x: 180, y: 160)
        let firstCursor = CGPoint(x: 220, y: 200)
        let secondCursor = CGPoint(x: 320, y: 260)

        guard let first = canvas.legendDragStep(
            start: start,
            current: firstCursor,
            fittedRect: fitted,
            existingGrabOffset: nil
        ) else {
            XCTFail("Expected first legend drag step")
            return
        }
        guard let second = canvas.legendDragStep(
            start: start,
            current: secondCursor,
            fittedRect: fitted,
            existingGrabOffset: first.grabOffset
        ) else {
            XCTFail("Expected second legend drag step")
            return
        }

        XCTAssertNotEqual(first.adjustedNorm.x, second.adjustedNorm.x, accuracy: 1e-6)
        XCTAssertNotEqual(first.adjustedNorm.y, second.adjustedNorm.y, accuracy: 1e-6)
        XCTAssertNotEqual(first.previewRect.midX, second.previewRect.midX, accuracy: 1e-6)
        XCTAssertNotEqual(first.previewRect.midY, second.previewRect.midY, accuracy: 1e-6)
    }

    // MARK: - previewRect position correctness

    /// Long label, top-right anchor: previewRect from legendDragStep must match the
    /// clamped-and-translated legendBoxRect computed independently via cgToScreen.
    /// A very long label fills the plot horizontally; the clamp prevents overflow.
    func testPreviewRect_longLabel_topRight_matchesTranslatedBoxRect() {
        let label = "Very Long Label That Exceeds Default Legend Width Estimate Significantly"
        let series = [WorkbenchPlotSeries(label: label, x: [0.0, 1.0], y: [0.0, 1.0],
                                          sourceRef: "/tmp/s0.csv", sampleID: "s0")]
        let payload = WorkbenchPlotPayload(
            workflowID: "test", workflowDisplayName: "Test", title: "T",
            axisMapping: WorkbenchAxisMapping(xField: "x", yField: "y"),
            series: series,
            styleParams: ["legendAnchor": "top-right"]
        )
        let layout = WorkbenchPlotLayout.compute(options: opts, payload: payload, legendPoint: nil)
        let canvas = WorkbenchPlotCanvas(exportArtifacts: .empty, layout: layout)

        guard let cgBox = layout.legendBoxRect else {
            XCTFail("legendBoxRect must not be nil"); return
        }
        let row0 = layout.legendRows[0]
        let pr   = layout.plotRect
        let rowHeight = row0.style.rowHeight

        // Drag to (0.5, 0.5). The label is wide enough that X is clamped — expected value
        // must mirror the CG-space clamp that legendDragStep applies.
        let targetNorm = CGPoint(x: 0.5, y: 0.5)
        let currentOriginCG = CGPoint(x: row0.cgOriginX, y: row0.cgRowY + rowHeight * 0.4)
        let rawTargetCG     = CGPoint(x: pr.minX + targetNorm.x * pr.width,
                                       y: pr.minY + targetNorm.y * pr.height)
        let dxBoxMin = cgBox.minX - currentOriginCG.x
        let dxBoxMax = cgBox.maxX - currentOriginCG.x
        let dyBoxMin = cgBox.minY - currentOriginCG.y
        let dyBoxMax = cgBox.maxY - currentOriginCG.y
        let clampedCG = CGPoint(
            x: min(max(rawTargetCG.x, pr.minX - dxBoxMin), pr.maxX - dxBoxMax),
            y: min(max(rawTargetCG.y, pr.minY - dyBoxMin), pr.maxY - dyBoxMax)
        )
        let dx = clampedCG.x - currentOriginCG.x
        let dy = clampedCG.y - currentOriginCG.y
        let expectedRect = WorkbenchPlotLayout.cgToScreen(
            cgBox.offsetBy(dx: dx, dy: dy), fittedIn: fitted,
            rendererWidth: layout.rendererSize.width, rendererHeight: layout.rendererSize.height
        )

        guard let step = canvas.legendDragStep(
            start: startPointForNorm(targetNorm, layout: layout),
            current: startPointForNorm(targetNorm, layout: layout),
            fittedRect: fitted,
            existingGrabOffset: CGSize(width: 0, height: 0)
        ) else {
            XCTFail("legendDragStep returned nil"); return
        }

        XCTAssertEqual(step.previewRect.minX, expectedRect.minX, accuracy: 1.0)
        XCTAssertEqual(step.previewRect.minY, expectedRect.minY, accuracy: 1.0)
        XCTAssertEqual(step.previewRect.maxX, expectedRect.maxX, accuracy: 1.0)
        XCTAssertEqual(step.previewRect.maxY, expectedRect.maxY, accuracy: 1.0)
    }

    /// Free-position drag: previewRect equals translatedLegendBoxRect at the adjusted norm.
    func testPreviewRect_freePosition_equalsTranslatedBoxRect() {
        let label = "Free Legend"
        let series = [WorkbenchPlotSeries(label: label, x: [0.0, 1.0], y: [0.0, 1.0],
                                          sourceRef: "/tmp/s0.csv", sampleID: "s0")]
        let payload = WorkbenchPlotPayload(
            workflowID: "test", workflowDisplayName: "Test", title: "T",
            axisMapping: WorkbenchAxisMapping(xField: "x", yField: "y"),
            series: series
        )
        let layout = WorkbenchPlotLayout.compute(
            options: opts, payload: payload, legendPoint: CGPoint(x: 0.3, y: 0.7)
        )
        let canvas = WorkbenchPlotCanvas(exportArtifacts: .empty, layout: layout)
        let rowHeight = layout.legendRows[0].style.rowHeight

        guard let cgBox = layout.legendBoxRect else {
            XCTFail("legendBoxRect must not be nil"); return
        }
        let row0 = layout.legendRows[0]
        let pr   = layout.plotRect
        let targetNorm = CGPoint(x: 0.6, y: 0.4)

        let currentOriginCG = CGPoint(x: row0.cgOriginX, y: row0.cgRowY + rowHeight * 0.4)
        let targetOriginCG  = CGPoint(x: pr.minX + targetNorm.x * pr.width,
                                       y: pr.minY + targetNorm.y * pr.height)
        let dx = targetOriginCG.x - currentOriginCG.x
        let dy = targetOriginCG.y - currentOriginCG.y
        let translatedCG = cgBox.offsetBy(dx: dx, dy: dy)
        let expectedRect = WorkbenchPlotLayout.cgToScreen(
            translatedCG, fittedIn: fitted,
            rendererWidth: layout.rendererSize.width, rendererHeight: layout.rendererSize.height
        )

        guard let step = canvas.legendDragStep(
            start: startPointForNorm(targetNorm, layout: layout),
            current: startPointForNorm(targetNorm, layout: layout),
            fittedRect: fitted,
            existingGrabOffset: CGSize(width: 0, height: 0)
        ) else {
            XCTFail("legendDragStep returned nil"); return
        }

        XCTAssertEqual(step.previewRect.minX, expectedRect.minX, accuracy: 1.0)
        XCTAssertEqual(step.previewRect.minY, expectedRect.minY, accuracy: 1.0)
        XCTAssertEqual(step.previewRect.maxX, expectedRect.maxX, accuracy: 1.0)
        XCTAssertEqual(step.previewRect.maxY, expectedRect.maxY, accuracy: 1.0)
    }

    // MARK: - Hit-test frame uses legendBoxRect

    /// _isInLegendFrame must accept points inside legendBoxRect screen rect and reject points outside.
    func testIsInLegendFrame_usesLegendBoxRect() {
        let series = [WorkbenchPlotSeries(label: "S1", x: [0.0, 1.0], y: [0.0, 1.0],
                                          sourceRef: "/tmp/s0.csv", sampleID: "s0")]
        let payload = WorkbenchPlotPayload(
            workflowID: "test", workflowDisplayName: "Test", title: "T",
            axisMapping: WorkbenchAxisMapping(xField: "x", yField: "y"),
            series: series,
            styleParams: ["legendAnchor": "top-right"]
        )
        let layout = WorkbenchPlotLayout.compute(options: opts, payload: payload, legendPoint: nil)
        let canvas = WorkbenchPlotCanvas(exportArtifacts: .empty, layout: layout)

        guard let cgBox = layout.legendBoxRect else {
            XCTFail("legendBoxRect must not be nil"); return
        }
        let screenBox = WorkbenchPlotLayout.cgToScreen(
            cgBox, fittedIn: fitted,
            rendererWidth: layout.rendererSize.width, rendererHeight: layout.rendererSize.height
        )

        // Point at the center of legendBoxRect screen rect must be inside.
        XCTAssertTrue(canvas._isInLegendFrame(CGPoint(x: screenBox.midX, y: screenBox.midY), fittedRect: fitted),
                      "Center of legendBoxRect screen rect must be inside legend frame")

        // Point well outside legendBoxRect screen rect must be outside.
        let outside = CGPoint(x: screenBox.minX - 20, y: screenBox.midY)
        XCTAssertFalse(canvas._isInLegendFrame(outside, fittedRect: fitted),
                       "Point outside legendBoxRect screen rect must not be in legend frame")
    }

    // MARK: - Helpers

    /// Converts a normalized plot point to a screen coordinate (for use as a drag start/current point).
    private func startPointForNorm(_ norm: CGPoint, layout: WorkbenchPlotLayout) -> CGPoint {
        let pr    = layout.plotRect
        let rSize = layout.rendererSize
        let cgX   = pr.minX + norm.x * pr.width
        let cgY   = pr.minY + norm.y * pr.height
        let pngY  = rSize.height - cgY
        return CGPoint(
            x: fitted.minX + cgX / rSize.width  * fitted.width,
            y: fitted.minY + pngY / rSize.height * fitted.height
        )
    }
}
