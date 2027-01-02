import AnalysisFramework
import Foundation
import SpinLabCore

/// SpinLab's one adapter to the analyses: what is in the Library, as the table any analysis takes. R_AHE of every harmonic as `analyze run`
/// gives it, one row for each Dataset and harmonic; or, for an analysis that asks for the `voltage`, the sweep itself as it was read, one
/// row for each reading. An analysis that needs something else gets a column here and nowhere else.
struct AnalysisLibraryTable {
    typealias Sweep = ThreeOmegaReadOnlyAnalysis.Sweep

    static let methods = ["HFE", "WA"]

    /// One reading of a sweep: nothing taken off, nothing fitted.
    struct Reading {
        /// Its row in the Dataset, the same for all harmonics.
        var point: Int
        var fieldT: Double, voltage: Double
    }

    struct Row {
        var sweep: Sweep
        var harmonic: Int
        var value: Double?
        /// Why there is no value.
        var absence = ""
        /// As the group has them that was measured alike: a few millikelvin do not make two temperatures, and one excitation is the same
        /// number at every temperature of the Sample.
        var temperatureK: Double, currentRmsA: Double, frequencyHz: Double?
        /// For multi-sample and parameter-comparison analyses.
        var sampleName = ""
        var substrate = ""
        var parameterName: String?
        var parameterValue: Double?
        /// For an analysis of whole sweeps only.
        var reading: Reading?
    }

    /// Whether this analysis reads whole sweeps and not their R_AHE.
    static func readsSweeps(_ analysis: Analysis) -> Bool { analysis.columns.contains { $0.name == "voltage" } }
    static func takesMultipleSamples(_ analysis: Analysis) -> Bool { analysis.columns.contains { $0.name == "sample" } }
    static func takesParameter(_ analysis: Analysis) -> Bool { analysis.columns.contains { $0.name == "parameter" } }
    static func quantity(for analysis: Analysis) -> String { readsSweeps(analysis) ? "V(H)" : "R_AHE" }

    /// Resolves a `--by` parameter name to its canonical name, unit, and Growth tag IDs (empty for `temperature`).
    static func resolveParameter(_ name: String) -> (canonical: String, unit: String, tagIDs: [String])? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        if lowered == "temperature" || lowered == "temperaturek" || lowered == "t" {
            return ("temperature", "K", [])
        }
        let fromFacts = GrowthSearchFacts.tagIDs(forField: trimmed)
        let tagIDs: [String]
        if !fromFacts.isEmpty {
            tagIDs = fromFacts
        } else if let match = GrowthTagDictionary.tags.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            tagIDs = [match.id]
        } else {
            return nil
        }
        let canonical = tagIDs[0]
        let rawUnit = GrowthTagDictionary.tag(canonical)?.canonicalUnit ?? ""
        let unit = rawUnit.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "")
        return (canonical, unit.isEmpty ? "1" : unit, tagIDs)
    }

    /// Reads one numeric growth parameter for a Sample across its Growth layers (checking consistency) or legacy sampleNumericTags.
    static func growthValue(tagIDs: [String], entries: [MeasurementCatalogEntry], variableName: String) -> (value: Double?, problem: String?) {
        guard let entry = entries.first else {
            return (nil, "no catalog entry for sample")
        }
        if let layers = entry.growthLayers {
            var values: [Double] = []
            for layer in layers {
                for tagID in tagIDs {
                    if let val = layer[tagID], val.isFinite {
                        values.append(val)
                    }
                }
            }
            let unique = Set(values.map { (($0 * 1e9).rounded()) / 1e9 })
            if unique.isEmpty {
                return (nil, "missing growth parameter \(variableName)")
            }
            if unique.count > 1 {
                return (nil, "multiple growth layers have different \(variableName) values")
            }
            return (values[0], nil)
        }
        for tagID in tagIDs {
            if let val = entry.sampleNumericTags[tagID], val.isFinite {
                return (val, nil)
            }
        }
        return (nil, "missing growth parameter \(variableName)")
    }

    /// What an analysis can ask for, by name: the heading and the cell.
    private static let columns: [String: (header: String, cell: @Sendable (Row, _ same: Bool) -> String)] = [
        "value": ("value_ohm", { row, _ in row.value.map { "\($0)" } ?? "" }),
        "R_AHE": ("R_AHE_ohm", { row, _ in row.value.map { "\($0)" } ?? "" }),
        "harmonic": ("harmonic", { row, _ in "\(row.harmonic)" }),
        "angle": ("angle_deg", { row, _ in row.sweep.deviceAngleDeg.map { "\($0)" } ?? "" }),
        "device": ("device", { row, _ in row.sweep.device.replacingOccurrences(of: ",", with: " ") }),
        "sample": ("sample", { row, _ in row.sampleName.replacingOccurrences(of: ",", with: " ") }),
        "substrate": ("substrate", { row, _ in row.substrate.replacingOccurrences(of: ",", with: " ") }),
        "by": ("by", { row, _ in (row.parameterName ?? "").replacingOccurrences(of: ",", with: " ") }),
        "parameter": ("parameter_1", { row, _ in row.parameterValue.map { "\($0)" } ?? "" }),
        "temperature": ("temperature_K", { row, same in "\(same ? row.temperatureK : row.sweep.temperatureK)" }),
        "current": ("current_A", { row, same in "\(same ? row.currentRmsA : abs(row.sweep.currentRmsA))" }),
        "sweep": ("sweep", { row, _ in row.sweep.datasetID }),
        "point": ("point", { row, _ in row.reading.map { "\($0.point)" } ?? "" }),
        "field": ("field_T", { row, _ in row.reading.map { "\($0.fieldT)" } ?? "" }),
        "voltage": ("voltage_V", { row, _ in row.reading.map { "\($0.voltage)" } ?? "" }),
        "frequency": ("frequency_Hz", { row, same in (same ? row.frequencyHz : row.sweep.frequencyHz).map { "\($0)" } ?? "" }),
    ]
    /// Rows that differ in one of these may not be mixed without the analysis knowing.
    private static let conditions = ["harmonic", "device", "temperature", "current", "frequency"]

    /// The rows of these sweeps, with a value or the reason why not. Of several Samples they still need `bySeries`.
    static func rows(_ sweeps: [Sweep], method: String) -> [Row] {
        let datasets = Dictionary(grouping: sweeps, by: \.datasetID).sorted { $0.key < $1.key }.compactMap { _, all in all.min { $0.harmonic < $1.harmonic }.map { (first: $0, all: all) } }
        let limits = ThreeOmegaSampleComparison.Settings()
        let temperatures = ThreeOmegaSampleComparison.clusterByCondition(datasets, settings: limits) {
            .init(temperatureK: $0.first.temperatureK, currentA: 0, frequencyHz: nil, tieBreaker: $0.first.datasetID)
        }
        // Current and frequency over all temperatures at once, so that a device measured alike keeps one curve. They go by the lowest of
        // their group and not by the mean, which every further measurement would move.
        let excitations = ThreeOmegaSampleComparison.clusterByCondition(datasets, settings: limits) {
            .init(temperatureK: 0, currentA: abs($0.first.currentRmsA), frequencyHz: $0.first.frequencyHz, tieBreaker: $0.first.datasetID)
        }.map { group in
            (datasets: Set(group.map(\.first.datasetID)), currentRmsA: rounded(group.map { abs($0.first.currentRmsA) }.min() ?? 0), frequencyHz: group.compactMap(\.first.frequencyHz).min().map { rounded($0) })
        }
        return temperatures.flatMap { temperature in
            excitations.flatMap { excitation -> [Row] in
                let group = temperature.filter { excitation.datasets.contains($0.first.datasetID) }
                let mean = rounded(group.map(\.first.temperatureK).reduce(0, +) / Double(max(group.count, 1)))
                return group.flatMap { first, all in
                    Set(all.map(\.harmonic)).union([1]).sorted().map { harmonic in
                        let (value, absence) = self.value(harmonic, method, in: all)
                        return Row(sweep: all.first { $0.harmonic == harmonic } ?? first, harmonic: harmonic, value: value, absence: absence,
                                   temperatureK: mean, currentRmsA: excitation.currentRmsA, frequencyHz: excitation.frequencyHz)
                    }
                }
            }
        }
    }

    /// Rows of several Samples, each with the temperature, current and frequency of its own series: of the rows that agree in every other
    /// condition of this analysis and take part. Of all chosen Samples together, one that is in no result with them would move these numbers.
    /// Where temperatures follow each other more closely than the tolerance, another Sample can still move the border between two groups. They
    /// are then other comparisons, and publishing refuses the one that the Samples in it do not give alone.
    static func bySeries(_ rows: [Row], for analysis: Analysis, takesPart: (Row) -> Bool) -> [Row] {
        let measured = ["temperature", "current", "frequency"]
        let others = analysis.columns.filter { $0.need == .each && !measured.contains($0.name) }.compactMap { columns[$0.name]?.cell }
        var result = rows
        for series in Dictionary(grouping: rows.indices.filter { takesPart(rows[$0]) }, by: { index in others.map { $0(rows[index], true) } }).values {
            for group in ThreeOmegaSampleComparison.clusterByCondition(series, settings: .init(), key: {
                .init(temperatureK: rows[$0].sweep.temperatureK, currentA: abs(rows[$0].sweep.currentRmsA), frequencyHz: rows[$0].sweep.frequencyHz, tieBreaker: rows[$0].sweep.datasetID)
            }) {
                let sweeps = group.map { rows[$0].sweep }
                for index in group {
                    result[index].temperatureK = rounded(sweeps.map(\.temperatureK).reduce(0, +) / Double(sweeps.count))
                    result[index].currentRmsA = rounded(sweeps.map { abs($0.currentRmsA) }.min() ?? 0)
                    result[index].frequencyHz = sweeps.compactMap(\.frequencyHz).min().map { rounded($0) }
                }
            }
        }
        return result
    }

    /// The readings of the sweep this row stands for, each as a row; none where that harmonic was not recorded, which the answer then says.
    /// `point` is the row of the file, the same for every harmonic. So a reading that is missing in one harmonic leaves the others whole, and an
    /// analysis that needs two harmonics pairs them by their point.
    static func readings(_ row: Row, rootURL: URL, assets: LibraryAssetService) throws -> [Row] {
        let resolved = try assets.resolveMeasurementInput(datasetID: row.sweep.datasetID, expectedSampleUID: row.sweep.sampleUID, rootURL: rootURL)
        let reading = try ThreeOmegaStandardReader().read(resolved, harmonic: row.sweep.harmonic), signals = reading.signals
        let voltages = row.harmonic == 1 ? signals.v1 : signals.vN, leftOut = Set(reading.omittedRows)
        let points = (0..<(signals.field.count + leftOut.count)).filter { !leftOut.contains($0) }
        return zip(points, zip(signals.field, voltages)).filter(\.1.1.isFinite).map { point, values in
            var row = row
            row.reading = Reading(point: point, fieldT: values.0, voltage: values.1)
            return row
        }
    }

    /// The table of these rows with the columns this analysis asks for.
    static func table(_ rows: [Row], for analysis: Analysis, parameterUnit: String = "1", omitTemperatureCondition: Bool = false) throws -> AnalysisTable {
        if let missing = analysis.columns.first(where: { $0.need == .required && columns[$0.name] == nil }) {
            throw AppError.validation("The Library has no column \(missing.header), which \(analysis.name) needs. It has \(columns.values.map(\.header).sorted().joined(separator: ", ")). Give \(analysis.name) a table with --in")
        }
        if let untold = conditions.first(where: { name in !analysis.columns.contains { $0.name == name } }) {
            throw AppError.validation("\(analysis.name) does not say what it does with the column \(untold), so values that differ in it would be mixed. It has to ask for it, as .each when every value is to get its own result")
        }
        // When comparing across temperature (`--by temperature`), temperature is carried in `parameter_K`
        // rather than as a held `.each` condition, so omit `temperature_K` instead of emitting empty cells.
        let used = analysis.columns
            .filter { !(omitTemperatureCondition && $0.name == "temperature") }
            .compactMap { column in columns[column.name].map { (column: column, source: $0) } }
        let headers = used.map { $0.column.name == "parameter" ? "parameter_\(parameterUnit)" : $0.source.header } + [AnalysisTable.source]
        let lines = rows.map { row in
            (used.map { $0.source.cell(row, $0.column.need == .each) } + [row.sweep.datasetID]).joined(separator: ",")
        }
        return AnalysisTable(csv: ([headers.joined(separator: ",")] + lines).joined(separator: "\n"))
    }

    /// The 1ω value comes from the sweep of the lowest harmonic, and only when all used the same rows.
    static func value(_ harmonic: Int, _ method: String, in sweeps: [Sweep]) -> (Double?, absence: String) {
        if harmonic == 1, Set(sweeps.map(\.omittedRows)).count > 1 { return (nil, "the harmonics of this Dataset used different rows, so there is no single 1ω value") }
        guard let sweep = harmonic == 1 ? sweeps.min(by: { $0.harmonic < $1.harmonic }) : sweeps.first(where: { $0.harmonic == harmonic }) else { return (nil, "no \(harmonic)ω signal") }
        let value = switch (harmonic == 1, method == "HFE") {
        case (true, true): sweep.rahe1omegaHFEOhm
        case (true, false): sweep.rahe1omegaWAOhm
        case (false, true): sweep.raheHFEOhm
        case (false, false): sweep.raheWAOhm
        }
        return (value, sweep.absences.first { $0.quantity == "\(harmonic)ω \(method)" }?.reason ?? "the Dataset records no \(harmonic)ω signal")
    }
}
