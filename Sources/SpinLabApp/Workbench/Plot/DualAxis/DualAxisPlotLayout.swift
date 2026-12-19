import CoreGraphics
import CoreText
import Foundation

/// Geometry type for the dual-axis render path (Plot System-owned).
/// Parallel to WorkbenchPlotLayout and HeatmapPlotLayout; must not inherit or extend either.
/// Left Y-axis: left side of plotRect.  Right Y-axis: right side of plotRect.
/// Coordinate space: CG renderer (origin bottom-left, Y increases upward).
struct DualAxisPlotLayout: Sendable {

    struct Options: Sendable {
        var width: Int = 900
        var height: Int = 600
        var pixelScale: CGFloat = 2.0
        var paddingTop: CGFloat = 64
        var paddingBottom: CGFloat = 80
        var paddingLeft: CGFloat = 96
        var paddingRight: CGFloat = 96
    }

    /// Top margin reserved above the plot when the title is hidden — just breathing
    /// room, not a text lane. Mirrors WorkbenchPlotLayout / PlotAxisLayoutPlan.
    static let noTitleTopPadding: CGFloat = 24

    let rendererSize: CGSize
    /// Plot area in CG renderer pixel space.
    let plotRect: CGRect
    let titleCenter: CGPoint
    /// Whether the chart title should be drawn. When false, no top padding is
    /// reserved for it either.
    let showTitle: Bool
    let xLabelCenter: CGPoint
    /// Center for the left Y-axis label, drawn rotated 90° counter-clockwise.
    let leftYLabelCenter: CGPoint
    /// Center for the right Y-axis label, drawn rotated 90° clockwise.
    let rightYLabelCenter: CGPoint
    /// Shared X data range used for rendering.
    let axisXMin: Double
    let axisXMax: Double
    /// Independent left Y data range.
    let axisLeftYMin: Double
    let axisLeftYMax: Double
    /// Independent right Y data range.
    let axisRightYMin: Double
    let axisRightYMax: Double
    let xTicks: [PlotAxisTick]
    let leftYTicks: [PlotAxisTick]
    let rightYTicks: [PlotAxisTick]
    let legendBoxRect: CGRect?
    let legendOriginCG: CGPoint?

    /// Non-overlapping union hit rects (tick + label) for X, Left-Y, and Right-Y axes
    /// in CG renderer pixel space (origin bottom-left).
    var xAxisHitRect: CGRect {
        CGRect(
            x: plotRect.minX,
            y: 0,
            width: plotRect.width,
            height: max(0, plotRect.minY)
        )
    }

    var leftYAxisHitRect: CGRect {
        CGRect(
            x: 0,
            y: plotRect.minY,
            width: max(0, plotRect.minX),
            height: plotRect.height
        )
    }

    var rightYAxisHitRect: CGRect {
        CGRect(
            x: plotRect.maxX,
            y: plotRect.minY,
            width: max(0, rendererSize.width - plotRect.maxX),
            height: plotRect.height
        )
    }

    var axisHitGeometry: PlotAxisHitGeometry {
        PlotAxisHitGeometry(
            rendererSize: rendererSize,
            xAxisHitRect: xAxisHitRect,
            leftYAxisHitRect: leftYAxisHitRect,
            rightYAxisHitRect: rightYAxisHitRect
        )
    }

    var legendDragGeometry: PlotLegendDragGeometry? {
        guard let legendBoxRect, let legendOriginCG else { return nil }
        return PlotLegendDragGeometry(
            rendererSize: rendererSize,
            plotRect: plotRect,
            legendBoxRect: legendBoxRect,
            currentLegendOriginCG: legendOriginCG
        )
    }

    // MARK: - Factory

    static func compute(
        payload: DualAxisPlotPayload,
        options: Options = .init(),
        style: WorkbenchChartStyle = .init(),
        displayState: DualAxisDisplayStateSnapshot = .default,
        legendPoint: CGPoint? = nil
    ) -> DualAxisPlotLayout {
        let validLeft = payload.leftSeries.filter {
            $0.x.count == $0.y.count && $0.x.contains(where: \.isFinite)
        }
        let validRight = payload.rightSeries.filter {
            $0.x.count == $0.y.count && $0.x.contains(where: \.isFinite)
        }
        return compute(
            payload: payload,
            validLeftSeries: validLeft,
            validRightSeries: validRight,
            options: options,
            style: style,
            displayState: displayState,
            legendPoint: legendPoint
        )
    }

    static func compute(
        payload: DualAxisPlotPayload,
        validLeftSeries: [DualAxisPlotSeries],
        validRightSeries: [DualAxisPlotSeries],
        options: Options = .init(),
        style: WorkbenchChartStyle = .init(),
        displayState: DualAxisDisplayStateSnapshot = .default,
        legendPoint: CGPoint? = nil
    ) -> DualAxisPlotLayout {
        let w = CGFloat(options.width)
        let h = CGFloat(options.height)
        let showTitle = displayState.showTitle
        let effectivePaddingTop = showTitle ? CGFloat(options.paddingTop) : Self.noTitleTopPadding

        let autoX = dataRange(from: (validLeftSeries + validRightSeries).flatMap(\.x))
        let autoLeftY = dataRange(from: validLeftSeries.flatMap(\.y))
        let autoRightY = dataRange(from: validRightSeries.flatMap(\.y))
        let rangeOverride = displayState.axisRangeOverride

        // Axis ranges; `topClearance` (default-legend headroom, `PlotLegendPlacement`) lifts an
        // automatic upper bound only, so a fixed bound is never changed.
        func ranges(topClearance: Double) -> (x: (Double, Double), left: (Double, Double), right: (Double, Double)) {
            func headroom(_ r: (min: Double, max: Double), auto: (min: Double, max: Double), manualMax: Double?)
                -> (min: Double, max: Double) {
                guard topClearance > 0, topClearance < 1, manualMax?.isFinite != true else { return r }
                return (r.min, max(r.max, r.min + (auto.max - r.min) / (1 - topClearance)))
            }
            let x = applyRangeOverride(auto: autoX, manualMin: rangeOverride?.xMin, manualMax: rangeOverride?.xMax)
            let l = applyRangeOverride(auto: autoLeftY, manualMin: rangeOverride?.leftYMin, manualMax: rangeOverride?.leftYMax)
            let r = applyRangeOverride(auto: autoRightY, manualMin: rangeOverride?.rightYMin, manualMax: rangeOverride?.rightYMax)
            return (x, headroom(l, auto: autoLeftY, manualMax: rangeOverride?.leftYMax),
                    headroom(r, auto: autoRightY, manualMax: rangeOverride?.rightYMax))
        }

        var legendAnchor = "top-right"
        var topClearance = 0.0
        let hasChosenAnchor = !(payload.styleParams["legendAnchor"] ?? "").isEmpty
        if legendPoint == nil, !hasChosenAnchor, !(validLeftSeries + validRightSeries).isEmpty {
            // Default legend position: keep it clear of the data (specs/05, `PlotLegendPlacement`).
            let r0 = ranges(topClearance: 0)
            let rect0 = plotArea(
                options: options, style: style, effectivePaddingTop: effectivePaddingTop, ranges: r0
            )
            func curves(_ series: [DualAxisPlotSeries], y: (Double, Double)) -> [PlotLegendPlacement.Curve] {
                series.compactMap {
                    PlotLegendPlacement.curve(
                        x: $0.x, y: $0.y, line: $0.renderMode != .scatter, plotRect: rect0,
                        xRange: r0.x, yRange: y
                    )
                }
            }
            let all = curves(validLeftSeries, y: r0.left) + curves(validRightSeries, y: r0.right)
            let decision = PlotLegendPlacement.resolve(
                curves: all, plotRect: rect0, markerRadius: CGFloat(style.pointRadius ?? 3.5),
                edgeInset: legendEdgeInset,
                canAddHeadroom: rangeOverride?.leftYMax?.isFinite != true && rangeOverride?.rightYMax?.isFinite != true
            ) { anchor, rect in
                computeLegendGeometry(
                    payload: payload, plotRect: rect, legendPoint: nil, style: style, anchor: anchor
                ).boxRect
            }
            legendAnchor = decision.anchor
            topClearance = decision.topClearance
        }
        let resolved = ranges(topClearance: topClearance)
        let (xMin, xMax) = resolved.x
        let (leftYMin, leftYMax) = resolved.left
        let (rightYMin, rightYMax) = resolved.right

        let (xTickValues, xStep) = PlotAxisSpacingCalculator.niceTicks(
            min: xMin, max: xMax, targetCount: style.tickTargetX
        )
        let (leftYTickValues, leftStep) = PlotAxisSpacingCalculator.niceTicks(
            min: leftYMin, max: leftYMax, targetCount: style.effectiveTickTargetLeftY
        )
        let (rightYTickValues, rightStep) = PlotAxisSpacingCalculator.niceTicks(
            min: rightYMin, max: rightYMax, targetCount: style.effectiveTickTargetRightY
        )

        let plotRect = plotArea(
            options: options, style: style, effectivePaddingTop: effectivePaddingTop, ranges: resolved
        )
        let tickLen: CGFloat = 6
        let tickGap: CGFloat = 4
        let axisTitleLane = PlotTextMeasurer.measuredLineHeight(
            fontSize: style.axisTitleFontSize, fontName: style.fontName
        )

        let xRange = xMax - xMin
        let leftRange = leftYMax - leftYMin
        let rightRange = rightYMax - rightYMin

        let xTicks: [PlotAxisTick] = xTickValues.map { v in
            let cgX = xRange > 0
                ? plotRect.minX + CGFloat((v - xMin) / xRange) * plotRect.width
                : plotRect.midX
            let label = formatTick(v, step: xStep)
            return PlotAxisTick(
                value: v,
                label: label,
                tickPoint: CGPoint(x: cgX, y: plotRect.minY),
                labelPoint: CGPoint(x: cgX, y: plotRect.minY - tickLen - tickGap)
            )
        }

        let leftYTicks: [PlotAxisTick] = leftYTickValues.map { v in
            let cgY = leftRange > 0
                ? plotRect.minY + CGFloat((v - leftYMin) / leftRange) * plotRect.height
                : plotRect.midY
            let label = formatTick(v, step: leftStep)
            return PlotAxisTick(
                value: v,
                label: label,
                tickPoint: CGPoint(x: plotRect.minX, y: cgY),
                labelPoint: CGPoint(x: plotRect.minX - tickLen - tickGap, y: cgY)
            )
        }

        let rightYTicks: [PlotAxisTick] = rightYTickValues.map { v in
            let cgY = rightRange > 0
                ? plotRect.minY + CGFloat((v - rightYMin) / rightRange) * plotRect.height
                : plotRect.midY
            let label = formatTick(v, step: rightStep)
            return PlotAxisTick(
                value: v,
                label: label,
                tickPoint: CGPoint(x: plotRect.maxX, y: cgY),
                labelPoint: CGPoint(x: plotRect.maxX + tickLen + tickGap, y: cgY)
            )
        }

        let titleCenter = CGPoint(x: plotRect.midX, y: h - effectivePaddingTop * 0.45)
        let xLabelCenter = CGPoint(x: plotRect.midX, y: CGFloat(options.paddingBottom) * 0.35)
        let leftYLabelCenter = CGPoint(x: axisTitleLane * 0.5 + 4, y: plotRect.midY)
        let rightYLabelCenter = CGPoint(x: w - axisTitleLane * 0.5 - 4, y: plotRect.midY)

        let legendOriginAndBox = computeLegendGeometry(
            payload: payload,
            plotRect: plotRect,
            legendPoint: legendPoint,
            style: style,
            anchor: legendAnchor
        )

        return DualAxisPlotLayout(
            rendererSize: CGSize(width: w, height: h),
            plotRect: plotRect,
            titleCenter: titleCenter,
            showTitle: showTitle,
            xLabelCenter: xLabelCenter,
            leftYLabelCenter: leftYLabelCenter,
            rightYLabelCenter: rightYLabelCenter,
            axisXMin: xMin,
            axisXMax: xMax,
            axisLeftYMin: leftYMin,
            axisLeftYMax: leftYMax,
            axisRightYMin: rightYMin,
            axisRightYMax: rightYMax,
            xTicks: xTicks,
            leftYTicks: leftYTicks,
            rightYTicks: rightYTicks,
            legendBoxRect: legendOriginAndBox.boxRect,
            legendOriginCG: legendOriginAndBox.originCG
        )
    }

    private static let legendEdgeInset: CGFloat = 8

    /// Plot area for the given axis ranges (tick label widths set the side margins).
    private static func plotArea(
        options: Options,
        style: WorkbenchChartStyle,
        effectivePaddingTop: CGFloat,
        ranges: (x: (Double, Double), left: (Double, Double), right: (Double, Double))
    ) -> CGRect {
        let (leftYTickValues, leftStep) = PlotAxisSpacingCalculator.niceTicks(
            min: ranges.left.0, max: ranges.left.1, targetCount: style.effectiveTickTargetLeftY
        )
        let (rightYTickValues, rightStep) = PlotAxisSpacingCalculator.niceTicks(
            min: ranges.right.0, max: ranges.right.1, targetCount: style.effectiveTickTargetRightY
        )
        let leftTickLabelWidth = PlotTextMeasurer.maxTickLabelWidth(
            leftYTickValues.map { formatTick($0, step: leftStep) },
            fontSize: style.tickLabelFontSize, fontName: style.fontName
        )
        let rightTickLabelWidth = PlotTextMeasurer.maxTickLabelWidth(
            rightYTickValues.map { formatTick($0, step: rightStep) },
            fontSize: style.tickLabelFontSize, fontName: style.fontName
        )
        let tickLen: CGFloat = 6
        let tickGap: CGFloat = 4
        let axisTitleLane = PlotTextMeasurer.measuredLineHeight(
            fontSize: style.axisTitleFontSize, fontName: style.fontName
        )
        let axisTitleGap: CGFloat = 8
        let requiredLeft = max(
            options.paddingLeft,
            axisTitleLane + axisTitleGap + leftTickLabelWidth + tickGap + tickLen
        )
        let requiredRight = max(
            options.paddingRight,
            tickLen + tickGap + rightTickLabelWidth + axisTitleGap + axisTitleLane
        )
        return CGRect(
            x: requiredLeft,
            y: CGFloat(options.paddingBottom),
            width: max(0, CGFloat(options.width) - requiredLeft - requiredRight),
            height: max(0, CGFloat(options.height) - effectivePaddingTop - CGFloat(options.paddingBottom))
        )
    }

    // MARK: - Helpers

    static func dataRange(from values: [Double]) -> (min: Double, max: Double) {
        guard let range = PlotFiniteRange.compute(values) else { return (0, 1) }
        guard range.max > range.min else { return (range.min - 1, range.min + 1) }
        return (range.min, range.max)
    }

    static func applyRangeOverride(
        auto: (min: Double, max: Double),
        manualMin: Double?,
        manualMax: Double?
    ) -> (min: Double, max: Double) {
        let lo = manualMin?.isFinite == true ? manualMin! : auto.min
        let hi = manualMax?.isFinite == true ? manualMax! : auto.max
        guard hi > lo else { return auto }
        return (lo, hi)
    }

    static func formatTick(_ value: Double, step: Double) -> String {
        if abs(value) < 1e-15 { return "0" }
        if step == 0 { return String(format: "%.3g", value) }
        if step >= 1e4 || (step > 0 && step < 0.01) {
            return String(format: "%.2g", value)
        } else if step >= 100 { return String(format: "%.0f", value) }
        else if step >= 10    { return String(format: "%.1f", value) }
        else if step >= 1     { return String(format: "%.0f", value) }
        else if step >= 0.1   { return String(format: "%.1f", value) }
        else if step >= 0.01  { return String(format: "%.2f", value) }
        else                   { return String(format: "%.2g", value) }
    }

    /// The line the legend draws for a label. The renderer draws this same line and the box is
    /// measured from it, so the text always sits inside the box (only a "math:" label is markup here).
    static func legendLabelLine(_ text: String, size: CGFloat, color: CGColor, style: WorkbenchChartStyle) -> CTLine {
        if MathMarkupRenderer.isMathLabel(text) {
            return MathMarkupRenderer.makeLine(
                text: MathMarkupRenderer.extractMathMarkup(text), size: size, color: color, style: style
            )
        }
        return style.makeTextLine(text, size: size, bold: false, color: color)
    }

    private static func computeLegendGeometry(
        payload: DualAxisPlotPayload,
        plotRect: CGRect,
        legendPoint: CGPoint?,
        style: WorkbenchChartStyle,
        anchor: String = "top-right"
    ) -> (boxRect: CGRect?, originCG: CGPoint?) {
        let seriesCount = payload.leftSeries.count + payload.rightSeries.count
        guard seriesCount > 0 else { return (nil, nil) }

        let rowH: CGFloat = style.legendFontSize + 8
        let symW: CGFloat = 22
        let symGap: CGFloat = 6
        let hPad: CGFloat = 8
        let vPad: CGFloat = 6
        let edgeInset = legendEdgeInset

        let maxLabelW = (payload.leftSeries + payload.rightSeries).map {
            max(0, CTLineGetBoundsWithOptions(
                legendLabelLine($0.label, size: style.legendFontSize, color: PlotTextPolicy.black, style: style), []
            ).width)
        }.max() ?? 60

        let boxW = hPad + symW + symGap + maxLabelW + hPad
        let boxH = vPad + rowH * CGFloat(seriesCount) + vPad

        let rawOriginCG: CGPoint
        if let legendPoint {
            let cx = min(max(legendPoint.x, 0), 1)
            let cy = min(max(legendPoint.y, 0), 1)
            rawOriginCG = CGPoint(
                x: plotRect.minX + cx * plotRect.width,
                y: plotRect.minY + cy * plotRect.height
            )
        } else {
            let boxX = anchor.hasSuffix("left") ? plotRect.minX + edgeInset : plotRect.maxX - boxW - edgeInset
            let boxY = anchor.hasPrefix("bottom") ? plotRect.minY + edgeInset : plotRect.maxY - boxH - edgeInset
            rawOriginCG = CGPoint(
                x: boxX + hPad,
                y: boxY + vPad + rowH * 0.5
            )
        }

        let rawBoxRect = CGRect(
            x: rawOriginCG.x - hPad,
            y: rawOriginCG.y - vPad - rowH * 0.5,
            width: boxW,
            height: boxH
        )
        let clampedOrigin = PlotLegendDragEngine.clampLegendOrigin(
            rawOriginCG,
            geometry: PlotLegendDragGeometry(
                rendererSize: CGSize(width: plotRect.width, height: plotRect.height),
                plotRect: plotRect,
                legendBoxRect: rawBoxRect,
                currentLegendOriginCG: rawOriginCG
            ),
            legendBoxRect: rawBoxRect
        )

        let dx = clampedOrigin.x - rawOriginCG.x
        let dy = clampedOrigin.y - rawOriginCG.y
        let clampedBoxRect = rawBoxRect.offsetBy(dx: dx, dy: dy)
        return (clampedBoxRect, clampedOrigin)
    }
}
