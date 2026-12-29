import Foundation

/// The one entry that turns field-sweep loops into drawable series, for the Workbench's stacked 3ω plots and for the batch
/// figures (`ThreeOmegaStandardFigureSet`). Plain values in, plain values out: it knows no Sample, device or extraction, and
/// reads no fit, HFE, WA or Hc. Offsets between the loops are the shared `SeriesVisualPlanner`, used as an option.
enum ThreeOmegaLoopDrawing {

    /// One loop as it is to be drawn: the field in tesla and the signal in its stored unit.
    struct Line: Sendable {
        var label: String
        var field: [Double]
        var values: [Double]
        var sourceRef: String? = nil
        var sampleID: String? = nil
        var metadata: [String: String] = [:]
        /// nil = the series' position in the palette.
        var colorSlot: Int? = nil
        /// nil = the colour itself (`WorkbenchPlotSeries.colorShade`).
        var colorShade: Double? = nil
        /// nil = the plain width.
        var lineWidth: Double? = nil
    }

    /// The shade of repeat number 1, 2, 3, …: the colour itself, then lighter and darker by turns. A shade belongs to the
    /// number alone, so it does not change when a sweep is added. After the fifth they start again; the number still tells.
    static func shade(ofRepeat number: Int) -> Double? {
        let shades: [Double?] = [nil, 0.5, -0.4, 0.25, -0.2]
        return shades[max(number - 1, 0) % shades.count]
    }

    /// Series metadata key: "1" keeps the series out of the legend.
    static let legendHiddenKey = "legendHidden"

    /// Display units of the axes (nil = the default unit of the quantity).
    struct Axes: Sendable {
        var fieldUnit: String?
        var quantity: WorkbenchPhysicalQuantity
        var unit: String?
    }

    /// One continuous series per loop: both field directions in scan order, one colour, one solid line.
    static func series(_ lines: [Line], axes: Axes) -> [WorkbenchPlotSeries] {
        lines.map { line in
            var series = WorkbenchPlotSeries(
                label: line.label,
                x: WorkbenchDisplayUnitSettings.convert(line.field, for: .externalMagneticField, to: axes.fieldUnit),
                y: WorkbenchDisplayUnitSettings.convert(line.values, for: axes.quantity, to: axes.unit),
                sourceRef: line.sourceRef,
                sampleID: line.sampleID,
                metadata: line.metadata,
                colorSlot: line.colorSlot,
                colorShade: line.colorShade
            )
            if let width = line.lineWidth { series.lineWidth = width }
            return series
        }
    }

    /// Order, visibility and the optional vertical offset (`gapFraction` nil = loops overlaid where they were recorded).
    static func plan(
        _ series: [WorkbenchPlotSeries], order: [String]? = nil, hidden: [String] = [], gapFraction: Double? = nil
    ) -> SeriesVisualPlan {
        SeriesVisualPlanner.plan(SeriesVisualPlanningInput(
            series: series,
            visualSeriesOrder: order,
            hiddenSeriesKeys: hidden,
            stackingPolicy: gapFraction.map { .uniformGapVertical(gapFraction: $0) } ?? .none
        ))
    }

    /// The unit that keeps the numbers readable: Ω, mΩ or μΩ by the largest value drawn.
    static func resistanceUnit(for values: [Double]) -> String {
        let largest = values.filter(\.isFinite).map(abs).max() ?? 0
        if largest >= 1 || largest == 0 { return "Ω" }
        return largest >= 1e-3 ? "mΩ" : "μΩ"
    }
}
