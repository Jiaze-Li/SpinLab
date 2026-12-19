import CoreGraphics
import Foundation

/// Where the default legend goes so it never hides a data point or curve (specs/05, Legend).
///
/// Applies only to the default position: no dragged legend point and no chosen anchor.
/// Rule, in order: the first corner (top-right, top-left, bottom-right, bottom-left) whose box
/// touches no point or line segment wins; if every corner is blocked and the upper axis bound is
/// automatic, the top-right legend stays and the y range gets headroom above the data;
/// otherwise the corner touching the least data is used.
enum PlotLegendPlacement {
    struct Decision: Equatable {
        let anchor: String
        /// Fraction of the plot height to keep free at the top (0 = no headroom needed).
        let topClearance: Double
    }

    static let anchors = ["top-right", "top-left", "bottom-right", "bottom-left"]

    /// Largest headroom fraction accepted; a longer legend falls back to the least-covered corner.
    static let maxClearance = 0.45

    static func resolve(
        payload: WorkbenchPlotPayload,
        options: WorkbenchChartRenderer.Options,
        plotRect: CGRect,
        bounds: PlotAxisBounds,
        markerRadius: CGFloat,
        legendStyle: WorkbenchPlotLayout.LegendStyle,
        legendBox: (_ anchor: String, _ plotRect: CGRect) -> CGRect?
    ) -> Decision {
        let fallback = Decision(anchor: anchors[0], topClearance: 0)
        guard plotRect.width > 0, plotRect.height > 0 else { return fallback }
        let xSpan = bounds.xMax - bounds.xMin, ySpan = bounds.yMax - bounds.yMin
        guard xSpan > 0, ySpan > 0 else { return fallback }

        func screen(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: plotRect.minX + CGFloat((x - bounds.xMin) / xSpan) * plotRect.width,
                    y: plotRect.minY + CGFloat((y - bounds.yMin) / ySpan) * plotRect.height)
        }

        let shown = payload.series + payload.seriesOverlays.map { $0.displaySeries ?? $0.series }
        let margin = markerRadius + 2
        let drawn: [(points: [CGPoint?], line: Bool, dots: Bool)] = shown.compactMap { s in
            guard s.x.count == s.y.count, !s.x.isEmpty else { return nil }
            let pts: [CGPoint?] = zip(s.x, s.y).map { x, y in
                WorkbenchChartRenderer.isFinitePoint(x, y) ? screen(x, y) : nil
            }
            return (pts, s.renderMode != .scatter, s.renderMode != .line)
        }

        func hits(_ box: CGRect) -> Int {
            let r = box.insetBy(dx: -margin, dy: -margin)
            var n = 0
            for s in drawn {
                var prev: CGPoint?
                for p in s.points {
                    if let p {
                        // A line series' vertices are on its path, so they count like dots.
                        if r.contains(p) { n += 1 }
                        else if s.line, let q = prev, segmentIntersects(q, p, r) { n += 1 }
                    }
                    prev = p
                }
            }
            return n
        }

        var best: (anchor: String, count: Int)?
        for anchor in anchors {
            guard let box = legendBox(anchor, plotRect) else { return fallback }
            let n = hits(box)
            if n == 0 { return Decision(anchor: anchor, topClearance: 0) }
            if best == nil || n < best!.count { best = (anchor, n) }
        }

        // Every corner is blocked: make room above the data (automatic upper bound only).
        if options.fixedYMax == nil, let box = legendBox("top-right", plotRect) {
            let clearance = Double((box.height + legendStyle.edgeInset + margin + 2) / plotRect.height)
            if clearance <= maxClearance { return Decision(anchor: "top-right", topClearance: clearance) }
        }
        return Decision(anchor: best?.anchor ?? anchors[0], topClearance: 0)
    }

    /// Liang–Barsky: does segment a–b meet rect r?
    static func segmentIntersects(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> Bool {
        var t0: CGFloat = 0, t1: CGFloat = 1
        let dx = b.x - a.x, dy = b.y - a.y
        let checks: [(CGFloat, CGFloat)] = [
            (-dx, a.x - r.minX), (dx, r.maxX - a.x), (-dy, a.y - r.minY), (dy, r.maxY - a.y)
        ]
        for (p, q) in checks {
            if p == 0 {
                if q < 0 { return false }
            } else {
                let t = q / p
                if p < 0 { if t > t1 { return false }; t0 = max(t0, t) }
                else { if t < t0 { return false }; t1 = min(t1, t) }
            }
        }
        return true
    }
}
