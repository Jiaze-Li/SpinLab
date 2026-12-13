import Foundation

// MARK: - DualAxis color/style primitives

/// Template color roles for the DualAxis render path.
/// These are display roles only; they must not encode workflow physics.
enum DualAxisColorRole: String, Codable, Hashable, Sendable, CaseIterable {
    case leftAxisBlue
    case rightAxisRed
    case black
    case gray
    case green
    case orange
    case purple
    case teal
}

/// Whether the renderer visually pairs the left/right axis colors with the left/right series.
enum DualAxisAxisColorPolicy: String, Codable, Hashable, Sendable, CaseIterable {
    case templatePaired
    case monochrome
}

enum DualAxisLinePattern: String, Codable, Hashable, Sendable, CaseIterable {
    case solid
    case dashed
}

enum DualAxisMarkerShape: String, Codable, Hashable, Sendable, CaseIterable {
    case circle
    case square
}

enum DualAxisMarkerFill: String, Codable, Hashable, Sendable, CaseIterable {
    case filled
    case open
}

/// Generic visual style for one DualAxis series family.
/// Values are display-state knobs and are not workflow semantics.
struct DualAxisSeriesVisualStyle: Codable, Hashable, Sendable {
    var renderMode: SeriesRenderMode?
    var lineWidth: Double?
    var pointRadius: Double?
    var linePattern: DualAxisLinePattern
    var markerShape: DualAxisMarkerShape
    var markerFill: DualAxisMarkerFill
    var colorRole: DualAxisColorRole?

    init(
        renderMode: SeriesRenderMode? = nil,
        lineWidth: Double? = nil,
        pointRadius: Double? = nil,
        linePattern: DualAxisLinePattern = .solid,
        markerShape: DualAxisMarkerShape = .circle,
        markerFill: DualAxisMarkerFill = .filled,
        colorRole: DualAxisColorRole? = nil
    ) {
        self.renderMode = renderMode
        self.lineWidth = lineWidth
        self.pointRadius = pointRadius
        self.linePattern = linePattern
        self.markerShape = markerShape
        self.markerFill = markerFill
        self.colorRole = colorRole
    }

    static let leftTemplate = DualAxisSeriesVisualStyle(
        linePattern: .solid,
        markerShape: .square,
        markerFill: .open,
        colorRole: .leftAxisBlue
    )

    static let rightTemplate = DualAxisSeriesVisualStyle(
        linePattern: .dashed,
        markerShape: .circle,
        markerFill: .filled,
        colorRole: .rightAxisRed
    )
}

// MARK: - DualAxis axis ranges

/// Manual range overrides for a DualAxis chart. nil bounds use the auto range.
struct DualAxisAxisRangeOverride: Codable, Hashable, Sendable {
    var xMin: Double?
    var xMax: Double?
    var leftYMin: Double?
    var leftYMax: Double?
    var rightYMin: Double?
    var rightYMax: Double?

    init(
        xMin: Double? = nil,
        xMax: Double? = nil,
        leftYMin: Double? = nil,
        leftYMax: Double? = nil,
        rightYMin: Double? = nil,
        rightYMax: Double? = nil
    ) {
        self.xMin = xMin
        self.xMax = xMax
        self.leftYMin = leftYMin
        self.leftYMax = leftYMax
        self.rightYMin = rightYMin
        self.rightYMax = rightYMax
    }

    var isEmpty: Bool {
        xMin == nil && xMax == nil &&
        leftYMin == nil && leftYMax == nil &&
        rightYMin == nil && rightYMax == nil
    }
}

enum DualAxisAxisRangeBound: Sendable {
    case xMin, xMax, leftYMin, leftYMax, rightYMin, rightYMax
}

/// Pure reducer used by DualAxis controls. Invalid finite pairs are rejected without mutating
/// state. When `layout` is supplied, a bound left at auto (no explicit override on that side)
/// validates against its rendered auto value instead of skipping the check — mirroring
/// Cartesian XY's `TabRenderManager.updateAxisBound`, so a partial override (e.g. only xMin set)
/// can still be rejected if it would cross the auto value on the untouched side.
func dualAxisRangeOverrideByUpdating(
    _ current: DualAxisAxisRangeOverride?,
    bound: DualAxisAxisRangeBound,
    value: Double?,
    layout: DualAxisPlotLayout? = nil
) -> DualAxisAxisRangeOverride? {
    if let value, !value.isFinite { return current }

    var next = current ?? DualAxisAxisRangeOverride()
    switch bound {
    case .xMin:      next.xMin = value
    case .xMax:      next.xMax = value
    case .leftYMin:  next.leftYMin = value
    case .leftYMax:  next.leftYMax = value
    case .rightYMin: next.rightYMin = value
    case .rightYMax: next.rightYMax = value
    }

    guard isValidRangePair(min: next.xMin ?? layout?.axisXMin, max: next.xMax ?? layout?.axisXMax),
          isValidRangePair(min: next.leftYMin ?? layout?.axisLeftYMin, max: next.leftYMax ?? layout?.axisLeftYMax),
          isValidRangePair(min: next.rightYMin ?? layout?.axisRightYMin, max: next.rightYMax ?? layout?.axisRightYMax) else {
        return current
    }

    return next.isEmpty ? nil : next
}

enum DualAxisAxis: Sendable {
    case x, leftY, rightY
}

/// Atomically clears both bounds of a single axis without affecting the other two axes.
func dualAxisRangeOverrideByResetting(
    _ current: DualAxisAxisRangeOverride?,
    axis: DualAxisAxis
) -> DualAxisAxisRangeOverride? {
    guard var next = current else { return nil }
    switch axis {
    case .x:
        next.xMin = nil
        next.xMax = nil
    case .leftY:
        next.leftYMin = nil
        next.leftYMax = nil
    case .rightY:
        next.rightYMin = nil
        next.rightYMax = nil
    }
    return next.isEmpty ? nil : next
}

private func isValidRangePair(min: Double?, max: Double?) -> Bool {
    guard let min, let max else { return true }
    return min.isFinite && max.isFinite && max > min
}

// MARK: - DualAxis display state

/// Mutable display-state model edited by DualAxis controls.
/// Renderers consume `DualAxisDisplayStateSnapshot`, not this live state object.
struct DualAxisDisplayState: Codable, Hashable, Sendable {
    var titleOverride: String
    var xLabelOverride: String
    var leftYLabelOverride: String
    var rightYLabelOverride: String
    var axisRangeOverride: DualAxisAxisRangeOverride?
    var leftSeriesStyle: DualAxisSeriesVisualStyle
    var rightSeriesStyle: DualAxisSeriesVisualStyle
    var axisColorPolicy: DualAxisAxisColorPolicy
    /// Whether the chart title is visible. Default true.
    var showTitle: Bool

    init(
        titleOverride: String = "",
        xLabelOverride: String = "",
        leftYLabelOverride: String = "",
        rightYLabelOverride: String = "",
        axisRangeOverride: DualAxisAxisRangeOverride? = nil,
        leftSeriesStyle: DualAxisSeriesVisualStyle = .leftTemplate,
        rightSeriesStyle: DualAxisSeriesVisualStyle = .rightTemplate,
        axisColorPolicy: DualAxisAxisColorPolicy = .templatePaired,
        showTitle: Bool = true
    ) {
        self.titleOverride = titleOverride
        self.xLabelOverride = xLabelOverride
        self.leftYLabelOverride = leftYLabelOverride
        self.rightYLabelOverride = rightYLabelOverride
        self.axisRangeOverride = axisRangeOverride
        self.leftSeriesStyle = leftSeriesStyle
        self.rightSeriesStyle = rightSeriesStyle
        self.axisColorPolicy = axisColorPolicy
        self.showTitle = showTitle
    }

    init(_ snapshot: DualAxisDisplayStateSnapshot) {
        self.init(
            titleOverride: snapshot.titleOverride,
            xLabelOverride: snapshot.xLabelOverride,
            leftYLabelOverride: snapshot.leftYLabelOverride,
            rightYLabelOverride: snapshot.rightYLabelOverride,
            axisRangeOverride: snapshot.axisRangeOverride,
            leftSeriesStyle: snapshot.leftSeriesStyle,
            rightSeriesStyle: snapshot.rightSeriesStyle,
            axisColorPolicy: snapshot.axisColorPolicy,
            showTitle: snapshot.showTitle
        )
    }

    func snapshot() -> DualAxisDisplayStateSnapshot {
        DualAxisDisplayStateSnapshot(
            titleOverride: titleOverride,
            xLabelOverride: xLabelOverride,
            leftYLabelOverride: leftYLabelOverride,
            rightYLabelOverride: rightYLabelOverride,
            axisRangeOverride: axisRangeOverride,
            leftSeriesStyle: leftSeriesStyle,
            rightSeriesStyle: rightSeriesStyle,
            axisColorPolicy: axisColorPolicy,
            showTitle: showTitle
        )
    }

    /// What the Workbench draws: never a title (the Workbench has no title controls; a stored Plot keeps its own).
    func workbenchSnapshot() -> DualAxisDisplayStateSnapshot {
        var snap = snapshot()
        snap.showTitle = false
        return snap
    }

    private enum CodingKeys: String, CodingKey {
        case titleOverride
        case xLabelOverride
        case leftYLabelOverride
        case rightYLabelOverride
        case axisRangeOverride
        case leftSeriesStyle
        case rightSeriesStyle
        case axisColorPolicy
        case showTitle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        titleOverride = try c.decodeIfPresent(String.self, forKey: .titleOverride) ?? ""
        xLabelOverride = try c.decodeIfPresent(String.self, forKey: .xLabelOverride) ?? ""
        leftYLabelOverride = try c.decodeIfPresent(String.self, forKey: .leftYLabelOverride) ?? ""
        rightYLabelOverride = try c.decodeIfPresent(String.self, forKey: .rightYLabelOverride) ?? ""
        axisRangeOverride = try c.decodeIfPresent(DualAxisAxisRangeOverride.self, forKey: .axisRangeOverride)
        leftSeriesStyle = try c.decodeIfPresent(DualAxisSeriesVisualStyle.self, forKey: .leftSeriesStyle) ?? .leftTemplate
        rightSeriesStyle = try c.decodeIfPresent(DualAxisSeriesVisualStyle.self, forKey: .rightSeriesStyle) ?? .rightTemplate
        axisColorPolicy = try c.decodeIfPresent(DualAxisAxisColorPolicy.self, forKey: .axisColorPolicy) ?? .templatePaired
        showTitle = try c.decodeIfPresent(Bool.self, forKey: .showTitle) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(titleOverride, forKey: .titleOverride)
        try c.encode(xLabelOverride, forKey: .xLabelOverride)
        try c.encode(leftYLabelOverride, forKey: .leftYLabelOverride)
        try c.encode(rightYLabelOverride, forKey: .rightYLabelOverride)
        try c.encode(axisRangeOverride, forKey: .axisRangeOverride)
        try c.encode(leftSeriesStyle, forKey: .leftSeriesStyle)
        try c.encode(rightSeriesStyle, forKey: .rightSeriesStyle)
        try c.encode(axisColorPolicy, forKey: .axisColorPolicy)
        try c.encode(showTitle, forKey: .showTitle)
    }
}

/// Immutable snapshot captured before render.
/// This is the only display-state object the DualAxis pipeline/renderer should read.
struct DualAxisDisplayStateSnapshot: Codable, Hashable, Sendable {
    var titleOverride: String
    var xLabelOverride: String
    var leftYLabelOverride: String
    var rightYLabelOverride: String
    var axisRangeOverride: DualAxisAxisRangeOverride?
    var leftSeriesStyle: DualAxisSeriesVisualStyle
    var rightSeriesStyle: DualAxisSeriesVisualStyle
    var axisColorPolicy: DualAxisAxisColorPolicy
    /// Whether the chart title is visible. Default true.
    var showTitle: Bool

    init(
        titleOverride: String = "",
        xLabelOverride: String = "",
        leftYLabelOverride: String = "",
        rightYLabelOverride: String = "",
        axisRangeOverride: DualAxisAxisRangeOverride? = nil,
        leftSeriesStyle: DualAxisSeriesVisualStyle = .leftTemplate,
        rightSeriesStyle: DualAxisSeriesVisualStyle = .rightTemplate,
        axisColorPolicy: DualAxisAxisColorPolicy = .templatePaired,
        showTitle: Bool = true
    ) {
        self.titleOverride = titleOverride
        self.xLabelOverride = xLabelOverride
        self.leftYLabelOverride = leftYLabelOverride
        self.rightYLabelOverride = rightYLabelOverride
        self.axisRangeOverride = axisRangeOverride
        self.leftSeriesStyle = leftSeriesStyle
        self.rightSeriesStyle = rightSeriesStyle
        self.axisColorPolicy = axisColorPolicy
        self.showTitle = showTitle
    }

    static let `default` = DualAxisDisplayStateSnapshot()

    func applying(to payload: DualAxisPlotPayload) -> DualAxisPlotPayload {
        var patched = payload
        if !titleOverride.isEmpty { patched.title = titleOverride }
        if !xLabelOverride.isEmpty { patched.xLabel = xLabelOverride }
        if !leftYLabelOverride.isEmpty { patched.leftYLabel = leftYLabelOverride }
        if !rightYLabelOverride.isEmpty { patched.rightYLabel = rightYLabelOverride }
        return patched
    }

    private enum CodingKeys: String, CodingKey {
        case titleOverride
        case xLabelOverride
        case leftYLabelOverride
        case rightYLabelOverride
        case axisRangeOverride
        case leftSeriesStyle
        case rightSeriesStyle
        case axisColorPolicy
        case showTitle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        titleOverride = try c.decodeIfPresent(String.self, forKey: .titleOverride) ?? ""
        xLabelOverride = try c.decodeIfPresent(String.self, forKey: .xLabelOverride) ?? ""
        leftYLabelOverride = try c.decodeIfPresent(String.self, forKey: .leftYLabelOverride) ?? ""
        rightYLabelOverride = try c.decodeIfPresent(String.self, forKey: .rightYLabelOverride) ?? ""
        axisRangeOverride = try c.decodeIfPresent(DualAxisAxisRangeOverride.self, forKey: .axisRangeOverride)
        leftSeriesStyle = try c.decodeIfPresent(DualAxisSeriesVisualStyle.self, forKey: .leftSeriesStyle) ?? .leftTemplate
        rightSeriesStyle = try c.decodeIfPresent(DualAxisSeriesVisualStyle.self, forKey: .rightSeriesStyle) ?? .rightTemplate
        axisColorPolicy = try c.decodeIfPresent(DualAxisAxisColorPolicy.self, forKey: .axisColorPolicy) ?? .templatePaired
        showTitle = try c.decodeIfPresent(Bool.self, forKey: .showTitle) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(titleOverride, forKey: .titleOverride)
        try c.encode(xLabelOverride, forKey: .xLabelOverride)
        try c.encode(leftYLabelOverride, forKey: .leftYLabelOverride)
        try c.encode(rightYLabelOverride, forKey: .rightYLabelOverride)
        try c.encode(axisRangeOverride, forKey: .axisRangeOverride)
        try c.encode(leftSeriesStyle, forKey: .leftSeriesStyle)
        try c.encode(rightSeriesStyle, forKey: .rightSeriesStyle)
        try c.encode(axisColorPolicy, forKey: .axisColorPolicy)
        try c.encode(showTitle, forKey: .showTitle)
    }
}
