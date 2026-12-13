import CoreGraphics
import Foundation

// MARK: - CGPointCodable

/// CGPoint wrapper for Codable. Shared across all workflows.
struct CGPointCodable: Codable, Hashable, Sendable {
    var x: Double
    var y: Double

    init(_ point: CGPoint) {
        self.x = point.x
        self.y = point.y
    }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

// MARK: - AxisRangeOverride

/// Per-tab axis range override. nil bounds fall back to auto-fit from data extents.
struct AxisRangeOverride: Codable, Hashable, Sendable {
    var xMin: Double?
    var xMax: Double?
    var yMin: Double?
    var yMax: Double?

    var isEmpty: Bool { xMin == nil && xMax == nil && yMin == nil && yMax == nil }
}

// MARK: - AxisRangeBound

/// Identifies one of the four axis range bounds for per-bound update callbacks.
enum AxisRangeBound: Sendable {
    case xMin, xMax, yMin, yMax
}

// MARK: - TabRenderState

    /// Per-tab display override state.
///
/// Captures all user-interactive display customizations for a single tab:
/// legend position, title/axis label overrides, series label renames.
/// Codable for AnalysisPack persistence. Workflow-agnostic.
struct TabRenderState: Codable, Hashable, Sendable {
    var legendPoint: CGPointCodable?
    var titleOverride: String = ""
    var xLabelOverride: String = ""
    var yLabelOverride: String = ""
    /// Stable-series-keyed legend label overrides.
    var seriesLabelOverrides: [String: String] = [:]
    /// Stable-series-keyed hidden series display state.
    /// Hidden series remain in analysis/pack data but are omitted from display paths.
    var hiddenSeriesKeys: [String] = []
    var hiddenPointLabelIndicesBySeries: [String: [Int]] = [:]
    // TODO(boundary): remove legacy Int-string key migration once all persisted packs are migrated to sampleID keys.
    /// User-defined visual series order keys.
    /// Contract: chip visual order == plot legend top-to-bottom order.
    /// nil = use workflow default visual order.
    /// Workflow adapters may derive renderer-internal order from this value, but
    /// TabRenderState itself must never store renderer-internal / stack bottom-to-top order.
    var seriesOrder: [String]? = nil
    /// Per-tab axis range override. nil = auto-fit from data extents.
    var axisRangeOverride: AxisRangeOverride? = nil
    /// Per-tab Cartesian XY tick-count override. nil = use WorkbenchChartStyle defaults.
    var tickOverride: PlotTickOverride? = nil
    /// Whether point tags are visible for this tab. Default false.
    var showPointTags: Bool = false
    /// Whether the chart title is drawn. New states draw none (specs/06 CS-9); a stored state
    /// without the key predates that and decodes as shown, so old Plots redraw as saved.
    var showTitle: Bool = false

    init(
        legendPoint: CGPointCodable? = nil,
        titleOverride: String = "",
        xLabelOverride: String = "",
        yLabelOverride: String = "",
        seriesLabelOverrides: [String: String] = [:],
        hiddenSeriesKeys: [String] = [],
        hiddenPointLabelIndicesBySeries: [String: [Int]] = [:],
        seriesOrder: [String]? = nil,
        axisRangeOverride: AxisRangeOverride? = nil,
        tickOverride: PlotTickOverride? = nil,
        showPointTags: Bool = false,
        showTitle: Bool = false
    ) {
        self.legendPoint = legendPoint
        self.titleOverride = titleOverride
        self.xLabelOverride = xLabelOverride
        self.yLabelOverride = yLabelOverride
        self.seriesLabelOverrides = seriesLabelOverrides
        self.hiddenSeriesKeys = hiddenSeriesKeys
        self.hiddenPointLabelIndicesBySeries = hiddenPointLabelIndicesBySeries
        self.seriesOrder = seriesOrder
        self.axisRangeOverride = axisRangeOverride
        self.tickOverride = tickOverride
        self.showPointTags = showPointTags
        self.showTitle = showTitle
    }

    private enum CodingKeys: String, CodingKey {
        case legendPoint
        case titleOverride
        case xLabelOverride
        case yLabelOverride
        case seriesLabelOverrides
        case hiddenSeriesKeys
        case hiddenPointLabelIndicesBySeries
        case seriesOrder
        case axisRangeOverride
        case tickOverride
        case showPointTags
        case showTitle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        legendPoint = try c.decodeIfPresent(CGPointCodable.self, forKey: .legendPoint)
        titleOverride = try c.decodeIfPresent(String.self, forKey: .titleOverride) ?? ""
        xLabelOverride = try c.decodeIfPresent(String.self, forKey: .xLabelOverride) ?? ""
        yLabelOverride = try c.decodeIfPresent(String.self, forKey: .yLabelOverride) ?? ""
        seriesLabelOverrides = try c.decodeIfPresent([String: String].self, forKey: .seriesLabelOverrides) ?? [:]
        hiddenSeriesKeys = try c.decodeIfPresent([String].self, forKey: .hiddenSeriesKeys) ?? []
        hiddenPointLabelIndicesBySeries = try c.decodeIfPresent([String: [Int]].self, forKey: .hiddenPointLabelIndicesBySeries) ?? [:]
        seriesOrder = try c.decodeIfPresent([String].self, forKey: .seriesOrder)
        axisRangeOverride = try c.decodeIfPresent(AxisRangeOverride.self, forKey: .axisRangeOverride)
        tickOverride = try c.decodeIfPresent(PlotTickOverride.self, forKey: .tickOverride)
        showPointTags = try c.decodeIfPresent(Bool.self, forKey: .showPointTags) ?? false
        // Missing key = saved before showTitle existed, when every title was drawn. Kept as true so a stored
        // Plot redraws as saved; the live Workbench hides it on restore (TabRenderManager.restoreStates).
        showTitle = try c.decodeIfPresent(Bool.self, forKey: .showTitle) ?? true
    }
}
