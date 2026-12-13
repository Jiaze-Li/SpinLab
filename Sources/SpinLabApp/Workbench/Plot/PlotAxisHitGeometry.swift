import CoreGraphics
import Foundation

/// Render-path-agnostic axis hit-test geometry in CG renderer pixel space (origin bottom-left).
/// Parallel to `PlotLegendDragGeometry`: Cartesian XY, DualAxis, and Heatmap (when spatial
/// axes are visible) each project their layout into this value type so `WorkbenchPlotCanvas`
/// stays decoupled from concrete render paths.
struct PlotAxisHitGeometry: Sendable, Equatable {
    enum Target: Equatable, Sendable {
        case xAxis
        case yAxis
        case leftYAxis
        case rightYAxis
    }

    let rendererSize: CGSize
    let xAxisHitRect: CGRect
    let yAxisHitRect: CGRect?
    let leftYAxisHitRect: CGRect?
    let rightYAxisHitRect: CGRect?

    init(
        rendererSize: CGSize,
        xAxisHitRect: CGRect,
        yAxisHitRect: CGRect? = nil,
        leftYAxisHitRect: CGRect? = nil,
        rightYAxisHitRect: CGRect? = nil
    ) {
        self.rendererSize = rendererSize
        self.xAxisHitRect = xAxisHitRect
        self.yAxisHitRect = yAxisHitRect
        self.leftYAxisHitRect = leftYAxisHitRect
        self.rightYAxisHitRect = rightYAxisHitRect
    }

    func rect(for target: Target) -> CGRect {
        switch target {
        case .xAxis: return xAxisHitRect
        case .yAxis: return yAxisHitRect ?? .zero
        case .leftYAxis: return leftYAxisHitRect ?? .zero
        case .rightYAxis: return rightYAxisHitRect ?? .zero
        }
    }

    func hitTest(location: CGPoint, coordinateContext: CoordinateContext) -> Target? {
        if !xAxisHitRect.isEmpty, coordinateContext.rendererToScreen(xAxisHitRect).contains(location) {
            return .xAxis
        }
        if let yRect = yAxisHitRect, !yRect.isEmpty, coordinateContext.rendererToScreen(yRect).contains(location) {
            return .yAxis
        }
        if let leftRect = leftYAxisHitRect, !leftRect.isEmpty, coordinateContext.rendererToScreen(leftRect).contains(location) {
            return .leftYAxis
        }
        if let rightRect = rightYAxisHitRect, !rightRect.isEmpty, coordinateContext.rendererToScreen(rightRect).contains(location) {
            return .rightYAxis
        }
        return nil
    }
}

/// Atomically clears both bounds of a single Cartesian axis without affecting the other axis.
func axisRangeOverrideByResetting(_ current: AxisRangeOverride?, axis: PlotTickAxis) -> AxisRangeOverride? {
    guard var next = current else { return nil }
    switch axis {
    case .x:
        next.xMin = nil
        next.xMax = nil
    case .y:
        next.yMin = nil
        next.yMax = nil
    }
    return next.isEmpty ? nil : next
}
