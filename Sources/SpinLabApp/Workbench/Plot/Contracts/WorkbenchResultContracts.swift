import Foundation
import SpinLabDomain

/// Field names recorded by the rendering and run trace contracts.
struct WorkbenchAxisMapping: Codable, Hashable, Sendable {
    var xField: String
    var yField: String
}

/// How a series is rendered on the chart.
enum SeriesRenderMode: String, Codable, Hashable, Sendable {
    case line
    case scatter
    case lineAndScatter
}

struct WorkbenchPlotSeries: Hashable, Sendable {
    var label: String
    var x: [Double]
    var y: [Double]
    var sourceRef: String?
    var sampleID: String?        // v5.3.6: stable series identity; nil = pre-5.3.6 data
    var renderMode: SeriesRenderMode
    var pointLabels: [String]   // per-point annotation text for scatter series (empty = none)
    var lineWidth: Double        // line width for line series; default 1.5

    /// When true, the render pipeline will not override this series' renderMode
    /// with the global style picker selection. Used for fit lines that must stay as lines.
    var renderModeLocked: Bool

    /// Sample/condition metadata carried from search hit through ingestion to plotting (v5.3.4).
    /// Used by LegendDimensionResolver to auto-infer the distinguishing dimension.
    /// Keys follow resolver chain keys: "temperature", "substrate", "energy", "pressure", "thickness".
    var metadata: [String: String]

    /// Palette slot to draw with; nil = the series' position. A figure that compares fixed things (a reference
    /// device against others) sets it so the same thing keeps its colour in every figure.
    var colorSlot: Int?

    /// Explicit opaque hex color (`#RRGGBB`) override (e.g. temperature gradient or black fit line).
    var colorHex: String?

    /// A lighter (above 0, up to 1 = white) or darker (below 0, down to -1 = black) shade of the series' colour; nil = the
    /// colour itself. Repeated sweeps of one thing keep its colour and differ in shade.
    var colorShade: Double?

    /// Draw the line dashed (a second sweep direction of the same device keeps its colour).
    var dashed: Bool

    /// Draw scatter markers as hollow circles (white fill, series-color stroke).
    var hollowMarkers: Bool

    init(
        label: String,
        x: [Double],
        y: [Double],
        sourceRef: String? = nil,
        sampleID: String? = nil,
        renderMode: SeriesRenderMode = .line,
        renderModeLocked: Bool = false,
        pointLabels: [String] = [],
        lineWidth: Double = 2.0,
        metadata: [String: String] = [:],
        colorSlot: Int? = nil,
        colorHex: String? = nil,
        colorShade: Double? = nil,
        dashed: Bool = false,
        hollowMarkers: Bool = false
    ) {
        self.label = label
        self.x = x
        self.y = y
        self.sourceRef = sourceRef
        self.sampleID = sampleID
        self.renderMode = renderMode
        self.renderModeLocked = renderModeLocked
        self.pointLabels = pointLabels
        self.lineWidth = lineWidth
        self.metadata = metadata
        self.colorSlot = colorSlot
        self.colorHex = colorHex
        self.colorShade = colorShade
        self.dashed = dashed
        self.hollowMarkers = hollowMarkers
    }

}

// MARK: - Codable migration (isScatter → renderMode)

extension WorkbenchPlotSeries: Codable {
    private enum CodingKeys: String, CodingKey {
        case label, x, y, sourceRef, sampleID, renderMode, renderModeLocked, pointLabels, lineWidth, metadata, colorSlot, colorHex, colorShade, dashed, hollowMarkers
        case isScatter  // legacy key — read-only
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label       = try c.decode(String.self, forKey: .label)
        x           = try c.decode([Double].self, forKey: .x)
        y           = try c.decode([Double].self, forKey: .y)
        sourceRef   = try c.decodeIfPresent(String.self, forKey: .sourceRef)
        sampleID    = try c.decodeIfPresent(String.self, forKey: .sampleID)
        pointLabels = try c.decodeIfPresent([String].self, forKey: .pointLabels) ?? []
        lineWidth   = try c.decodeIfPresent(Double.self, forKey: .lineWidth) ?? 1.5
        renderModeLocked = try c.decodeIfPresent(Bool.self, forKey: .renderModeLocked) ?? false
        metadata    = try c.decodeIfPresent([String: String].self, forKey: .metadata) ?? [:]
        colorSlot   = try c.decodeIfPresent(Int.self, forKey: .colorSlot)
        colorHex    = try c.decodeIfPresent(String.self, forKey: .colorHex)
        colorShade  = try c.decodeIfPresent(Double.self, forKey: .colorShade)
        dashed      = try c.decodeIfPresent(Bool.self, forKey: .dashed) ?? false
        hollowMarkers = try c.decodeIfPresent(Bool.self, forKey: .hollowMarkers) ?? false
        // Prefer renderMode; fall back to legacy isScatter
        if let mode = try? c.decode(SeriesRenderMode.self, forKey: .renderMode) {
            renderMode = mode
        } else if let scatter = try? c.decode(Bool.self, forKey: .isScatter) {
            renderMode = scatter ? .scatter : .line
        } else {
            renderMode = .line
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(label, forKey: .label)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encodeIfPresent(sourceRef, forKey: .sourceRef)
        try c.encodeIfPresent(sampleID, forKey: .sampleID)
        try c.encode(renderMode, forKey: .renderMode)
        if renderModeLocked { try c.encode(true, forKey: .renderModeLocked) }
        try c.encode(pointLabels, forKey: .pointLabels)
        try c.encode(lineWidth, forKey: .lineWidth)
        if !metadata.isEmpty { try c.encode(metadata, forKey: .metadata) }
        try c.encodeIfPresent(colorSlot, forKey: .colorSlot)
        try c.encodeIfPresent(colorHex, forKey: .colorHex)
        try c.encodeIfPresent(colorShade, forKey: .colorShade)
        if dashed { try c.encode(true, forKey: .dashed) }
        if hollowMarkers { try c.encode(true, forKey: .hollowMarkers) }
        // Do NOT encode isScatter — new format only
    }
}

struct WorkbenchPlotPayload: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var workflowID: String
    var workflowDisplayName: String
    var title: String
    var axisMapping: WorkbenchAxisMapping
    var series: [WorkbenchPlotSeries]
    /// Display overlays anchored to parent series identities.
    /// Overlays are rendered after the base series and excluded from legend inference,
    /// reorder, and stacking.
    var seriesOverlays: [WorkbenchPlotSeriesOverlay]
    var semanticParams: [String: String]
    var styleParams: [String: String]

    /// The metadata dimension that distinguishes series in this chart (v5.3.4).
    /// e.g. "Temperature (K)", "Substrate", "Energy". nil = not resolved or single series.
    var legendDimension: String?

    /// Whether the pipeline reverses `series` before rendering/stacking. (v5.3.4)
    /// WARNING: despite the name, this must not define user-facing legend/chip order.
    /// It is only allowed to affect renderer-internal stacking/draw order (e.g. which
    /// curve is drawn bottom-to-top). Canonical visual (legend/chip top-to-bottom) order
    /// comes from WorkbenchRenderPipeline.Input.seriesOrder / TabRenderState.seriesOrder —
    /// never from this flag.
    var reverseSeriesForLegend: Bool

    /// When true, WorkbenchPlotCanvas allows the user to drag-reorder curves. (v5.3.6)
    /// Only stacked plots (R(1ω), R(3ω)) opt in; non-stacked plots leave this false.
    var seriesReorderable: Bool

    init(
        schemaVersion: Int = 1,
        workflowID: String,
        workflowDisplayName: String,
        title: String,
        axisMapping: WorkbenchAxisMapping,
        series: [WorkbenchPlotSeries],
        seriesOverlays: [WorkbenchPlotSeriesOverlay] = [],
        semanticParams: [String: String] = [:],
        styleParams: [String: String] = [:],
        legendDimension: String? = nil,
        reverseSeriesForLegend: Bool = false,
        seriesReorderable: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.workflowID = workflowID
        self.workflowDisplayName = workflowDisplayName
        self.title = title
        self.axisMapping = axisMapping
        self.series = series
        self.seriesOverlays = seriesOverlays
        self.semanticParams = semanticParams
        self.styleParams = styleParams
        self.legendDimension = legendDimension
        self.reverseSeriesForLegend = reverseSeriesForLegend
        self.seriesReorderable = seriesReorderable
    }

    // Backward-compatible decode: legendDimension defaults nil, reverseSeriesForLegend defaults false
    // (legacy payloads should preserve original order; only new payloads that explicitly opt in get reversal).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion          = try c.decode(Int.self, forKey: .schemaVersion)
        workflowID             = try c.decode(String.self, forKey: .workflowID)
        workflowDisplayName    = try c.decode(String.self, forKey: .workflowDisplayName)
        title                  = try c.decode(String.self, forKey: .title)
        axisMapping            = try c.decode(WorkbenchAxisMapping.self, forKey: .axisMapping)
        series                 = try c.decode([WorkbenchPlotSeries].self, forKey: .series)
        seriesOverlays         = try c.decodeIfPresent([WorkbenchPlotSeriesOverlay].self, forKey: .seriesOverlays) ?? []
        semanticParams         = try c.decode([String: String].self, forKey: .semanticParams)
        styleParams            = try c.decode([String: String].self, forKey: .styleParams)
        legendDimension        = try c.decodeIfPresent(String.self, forKey: .legendDimension)
        reverseSeriesForLegend = try c.decodeIfPresent(Bool.self, forKey: .reverseSeriesForLegend) ?? false
        seriesReorderable      = try c.decodeIfPresent(Bool.self, forKey: .seriesReorderable) ?? false
    }
}

/// AHE metric extraction result of one series. Hc and R_AHE fail independently with explicit reasons.
struct AHEExtractedMetric: Equatable, Sendable {
    var hc: Double?
    var hcFailureReason: String?
    var rAHE: Double?
    var rAHEFailureReason: String?

    init(hc: Double?, hcFailureReason: String? = nil, rAHE: Double?, rAHEFailureReason: String? = nil) {
        self.hc = hc
        self.hcFailureReason = hcFailureReason
        self.rAHE = rAHE
        self.rAHEFailureReason = rAHEFailureReason
    }
}

/// Error produced when AHE metric extraction fails for one or more series.
enum AHEMetricExtractionError: Error, Equatable, Sendable {
    /// One or more series labels could not be parsed to extract a sampleKey.
    /// The associated value lists the unparseable labels for diagnostics.
    case unparseableLabels([String])
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
