import SpinLabCore

/// The recorded loops of raw-value plots as a table for later analysis: one row per loop, its labels, ΔR (`RawPlotLoop`)
/// and the reason where there is none. Loops are listed, never left out or judged.
enum RawPlotNumberTable {
    static let header = [
        "sample", "device", "temperature_K", "harmonic", "component", "current_mA", "delta_R", "unit", "loop_over_scatter", "no_value_because",
        "measured_at", "to_review", "file", "source", "plot",
    ]

    static func csv(_ records: [RawPlotRecord]) -> String {
        func number(_ value: Double?) -> String { value.map { "\($0)" } ?? "" }
        let rows = records.flatMap { record in
            record.plots.compactMap { plot -> [String]? in
                guard let loop = plot.loop else { return nil }
                return [
                    record.sampleName, record.device ?? "", number(plot.temperatureK), plot.harmonic.map(String.init) ?? "", plot.component ?? "",
                    number(plot.currentMA), number(loop.height), loop.unit, number(loop.ratio), loop.absent ?? "", record.measuredAt ?? "",
                    plot.review.joined(separator: "; "), record.fileName, record.sourceID, plot.id,
                ]
            }
        }
        return CSVText.table([header] + rows)
    }
}
