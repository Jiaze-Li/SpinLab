// Test-only conveniences over Plot System code: coordinate mapping, legend drag, tab state setup
// and test fixtures.
//
// Product code only maps rects between renderer and screen space and calls `PlotLegendDragEngine`
// directly, so these shorthands live with the tests that use them rather than in the app
// (unused-code rule 6a: code only tests call is not product code).
import CoreGraphics
import CoreText
import Foundation
@testable import SpinLabApp

extension CoordinateContext {
    /// Maps a renderer-space point (origin bottom-left) to screen space (origin top-left).
    func rendererToScreen(_ point: CGPoint) -> CGPoint {
        let scaleX = displayRect.width / rendererSize.width
        let scaleY = displayRect.height / rendererSize.height
        return CGPoint(
            x: displayRect.minX + point.x * scaleX,
            y: displayRect.minY + (rendererSize.height - point.y) * scaleY
        )
    }
}

extension WorkbenchPlotLayout {
    /// Maps a renderer-space rect into the fitted screen rect, as the canvas does.
    static func cgToScreen(
        _ cgRect: CGRect,
        fittedIn fitted: CGRect,
        rendererWidth: CGFloat,
        rendererHeight: CGFloat
    ) -> CGRect {
        CoordinateContext(
            rendererSize: CGSize(width: rendererWidth, height: rendererHeight),
            displayRect: fitted
        ).rendererToScreen(cgRect)
    }
}

extension WorkbenchPlotCanvas {
    struct LegendDragStep {
        let grabOffset: CGSize
        let adjustedNorm: CGPoint
        let previewRect: CGRect
    }

    private var testLegendGeometry: PlotLegendDragGeometry? {
        legendDragGeometry ?? layout?.legendDragGeometry
    }

    /// The drag step the canvas computes for a drag inside `fittedRect`.
    func legendDragStep(
        start: CGPoint,
        current: CGPoint,
        fittedRect: CGRect,
        existingGrabOffset: CGSize?
    ) -> LegendDragStep? {
        guard let geometry = testLegendGeometry else { return nil }
        let context = CoordinateContext(rendererSize: geometry.rendererSize, displayRect: fittedRect)
        guard let step = PlotLegendDragEngine.dragStep(
            start: start,
            current: current,
            geometry: geometry,
            coordinateContext: context,
            existingGrabOffset: existingGrabOffset
        ) else { return nil }
        return LegendDragStep(
            grabOffset: step.grabOffset,
            adjustedNorm: step.adjustedLegendPoint,
            previewRect: step.previewRect
        )
    }

    func currentLegendOriginCG() -> CGPoint {
        testLegendGeometry?.currentLegendOriginCG ?? .zero
    }

    func _isInLegendFrame(_ location: CGPoint, fittedRect: CGRect) -> Bool {
        guard let geometry = testLegendGeometry else { return false }
        let context = CoordinateContext(rendererSize: geometry.rendererSize, displayRect: fittedRect)
        return _isInLegendFrame(location, coordinateContext: context)
    }

    func _isInLegendFrame(_ location: CGPoint, coordinateContext: CoordinateContext) -> Bool {
        guard let geometry = testLegendGeometry else { return false }
        return PlotLegendDragEngine.isInsideLegend(location: location, geometry: geometry, coordinateContext: coordinateContext)
    }
}

extension TabRenderManager {
    /// Sets the global point tag visibility toggle for the active tab.
    func setShowPointTags(_ show: Bool) {
        tabStates[activeTab, default: TabRenderState()].pointTags.showPointTags = show
    }

    /// Hidden point-label indices for a tab, keyed by sampleID or Int-string.
    func hiddenPointLabelsBySampleID(for tab: Tab) -> [String: [Int]] {
        (tabStates[tab] ?? TabRenderState()).pointTags.hiddenPointLabelIndicesBySeries
    }

    /// Replaces the active tab's axis range override (nil or empty clears it).
    func updateAxisRangeOverride(_ override: AxisRangeOverride?) {
        if let override, !override.isEmpty {
            tabStates[activeTab, default: TabRenderState()].axisRangeOverride = override
        } else {
            tabStates[activeTab, default: TabRenderState()].axisRangeOverride = nil
        }
    }
}

extension HeatmapColorScale {
    /// SHA-256 of the approved Gwyddion palette CSV the heatmap colormap was copied from.
    static let approvedGwyddionPaletteSHA256 = "e146daecdcef85a77006ffe1f0008b2dbdb74f6db62bd7e41b9baec61aada04f"
}

extension PlotTextPolicy {
    /// True when the installed Arial resolves to the Arial family (false on a host without Arial).
    static var isArialInstalled: Bool {
        let f = font(name: regularFontName, size: 12)
        return (CTFontCopyFamilyName(f) as String) == "Arial"
    }
}

extension WorkbenchSeriesOrderKeyResolver {
    /// Identity key of one series on its own: explicit series identity key, then sourceRef, then
    /// sampleID, then the index. Matches `resolveIdentities` whenever the keys are already unique.
    static func resolve(for series: WorkbenchPlotSeries, originalIndex: Int) -> String {
        let explicit = series.metadata[seriesIdentityMetadataKey]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicit, !explicit.isEmpty { return explicit }
        if let sourceRef = series.sourceRef, !sourceRef.isEmpty { return sourceRef }
        if let sampleID = series.sampleID, !sampleID.isEmpty { return sampleID }
        return String(originalIndex)
    }

    static func resolveIdentityKeys(for series: [WorkbenchPlotSeries]) -> [String] {
        resolveIdentities(for: series).map(\.identityKey)
    }
}

extension WorkbenchPlotSeries {
    func withSeriesIdentityKey(_ key: String) -> WorkbenchPlotSeries {
        var copy = self
        copy.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey] = key
        return copy
    }
}

extension SeriesControlItem {
    /// Older tests name the display label `label`.
    var label: String {
        get { displayLabel }
        set { displayLabel = newValue }
    }

    init(
        identityKey: String,
        sampleID: String? = nil,
        sourceRef: String? = nil,
        label: String,
        originalIndex: Int,
        displayLabel: String? = nil,
        isVisible: Bool = true,
        canRename: Bool = true,
        canReorder: Bool = true,
        canMoveUp: Bool = false,
        canMoveDown: Bool = false
    ) {
        self.init(
            identityKey: identityKey,
            displayLabel: displayLabel ?? label,
            sourceRef: sourceRef,
            sampleID: sampleID,
            originalIndex: originalIndex,
            isVisible: isVisible,
            canRename: canRename,
            canReorder: canReorder,
            canMoveUp: canMoveUp,
            canMoveDown: canMoveDown
        )
    }
}

extension SeriesControlModel {
    var displayLabels: [String] { items.map(\.displayLabel) }
}

/// Series a dual-axis test payload draws: equal-length x/y with at least one finite x.
private func dualAxisDrawableSeries(_ series: [DualAxisPlotSeries]) -> [DualAxisPlotSeries] {
    series.filter { $0.x.count == $0.y.count && $0.x.contains(where: \.isFinite) }
}

extension DualAxisPlotLayout {
    /// Layout for a whole payload, keeping only the series that can be drawn.
    static func compute(
        payload: DualAxisPlotPayload,
        options: Options = .init(),
        style: WorkbenchChartStyle = .init(),
        displayState: DualAxisDisplayStateSnapshot = .default,
        legendPoint: CGPoint? = nil
    ) -> DualAxisPlotLayout {
        compute(
            payload: payload,
            validLeftSeries: dualAxisDrawableSeries(payload.leftSeries),
            validRightSeries: dualAxisDrawableSeries(payload.rightSeries),
            options: options,
            style: style,
            displayState: displayState,
            legendPoint: legendPoint
        )
    }
}

extension DualAxisChartRenderer {
    /// PNG for a whole payload, keeping only the series that can be drawn.
    func renderPNG(
        payload: DualAxisPlotPayload,
        options: DualAxisPlotLayout.Options = .init(),
        style: WorkbenchChartStyle = .init(),
        displayState: DualAxisDisplayStateSnapshot = .default,
        legendPoint: CGPoint? = nil
    ) throws -> Data {
        let validLeft = dualAxisDrawableSeries(payload.leftSeries)
        let validRight = dualAxisDrawableSeries(payload.rightSeries)
        let layout = DualAxisPlotLayout.compute(
            payload: payload,
            validLeftSeries: validLeft,
            validRightSeries: validRight,
            options: options,
            style: style,
            displayState: displayState,
            legendPoint: legendPoint
        )
        return try renderPNG(
            payload: payload,
            validLeftSeries: validLeft,
            validRightSeries: validRight,
            layout: layout,
            options: options,
            style: style,
            displayState: displayState
        )
    }
}

extension WorkbenchGraphicExportArtifacts {
    static let empty = WorkbenchGraphicExportArtifacts()
}
