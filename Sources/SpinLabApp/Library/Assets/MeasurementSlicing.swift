import Foundation
import SpinLabDomain

// MARK: - Task 11 P5a — one Source, several Datasets (design §4.2)
//
// A profile with `sliceBy` cuts the file into one Dataset per combination of those columns' values.
// Every combination must be one contiguous run of rows; a combination that comes back later is refused,
// because two measurements made at different times are never merged. If any run fails, the whole Source
// is refused: there is no half-standardized file. The run's identity is the cell text the file wrote.

/// One Dataset of a Source, with the identity of the run of rows it came from (`nil` = whole file).
struct SlicedStandardizedDataset: Sendable {
    let sliceKey: String?
    let dataset: StandardizedTableDataset
    /// Set for the Dataset of one channel of a file with several.
    var channelID: String? = nil

    func item() throws -> StandardizedDatasetItem {
        StandardizedDatasetItem(
            content: try MeasurementTableCodec.encode(mapped: dataset), signalLocators: channelID.map { [$0] } ?? [], sliceKey: sliceKey
        )
    }
}

extension MeasurementStandardizer {
    /// Shortest run of rows that can be a field sweep.
    static let minimumSweepRows = 5

    static func standardizeAll(
        measurement: LoadedMeasurement, profile: MeasurementMappingProfile, context: MeasurementMappingContext,
        appliedAt: String
    ) throws -> [SlicedStandardizedDataset] {
        try standardizeAllWithNotices(measurement: measurement, profile: profile, context: context, appliedAt: appliedAt).datasets
    }

    static func standardizeAllWithNotices(
        measurement: LoadedMeasurement, profile: MeasurementMappingProfile, context: MeasurementMappingContext,
        appliedAt: String
    ) throws -> (datasets: [SlicedStandardizedDataset], notices: [String]) {
        if profile.datasetPerChannel == true, let channels = context.effectiveChannels, channels.count > 1 {
            return (try standardizeChannels(
                measurement: measurement, profile: profile, context: context, channels: channels, appliedAt: appliedAt
            ), [])
        }
        guard let sliceBy = profile.sliceBy else {
            return ([SlicedStandardizedDataset(
                sliceKey: nil,
                dataset: try standardize(measurement: measurement, profile: profile, context: context, appliedAt: appliedAt)
            )], [])
        }
        try MeasurementMappingSelector.preflight(measurement)
        let runs = try contiguousRuns(measurement: measurement, sliceBy: sliceBy)
        var kept: [SlicedStandardizedDataset] = []
        var skipped: [String] = []
        for run in runs {
            let part = rows(of: measurement, run.rows)
            let dataset = try standardize(measurement: part, profile: profile, context: context, appliedAt: appliedAt, checkCompleteness: false)
            if case let .incomplete(reason) = MeasurementCompleteness.checkMappedSlice(dataset, source: part) {
                skipped.append("skipped incomplete run '\(run.key)': \(reason)")
                continue
            }
            try requireFieldSweep(dataset, key: run.key)
            kept.append(SlicedStandardizedDataset(sliceKey: run.key, dataset: dataset))
        }
        guard !kept.isEmpty else {
            throw StandardizationRejected(
                code: "incomplete_scan",
                detail: skipped.isEmpty ? "all runs were incomplete" : skipped.joined(separator: "; ")
            )
        }
        return (kept, skipped)
    }

    /// The one Dataset a correction may remake: the run this Dataset came from, and only if the file still
    /// gives exactly that one run (splitting or merging Datasets is not supported).
    static func standardizeRun(
        sliceKey: String?, measurement: LoadedMeasurement, profile: MeasurementMappingProfile,
        context: MeasurementMappingContext, appliedAt: String
    ) throws -> StandardizedTableDataset {
        let all = try standardizeAll(measurement: measurement, profile: profile, context: context, appliedAt: appliedAt)
        guard all.count == 1, let match = all.first(where: { $0.sliceKey == sliceKey }) else {
            throw StandardizationRejected(
                code: "slice_changed",
                detail: "the correction would give \(all.count) dataset(s) and none of them is the run this dataset came from; splitting or merging datasets is not supported"
            )
        }
        return match.dataset
    }

    /// The identity text: each `sliceBy` column with its original cell text, in the profile's order.
    private static func identity(_ texts: [String], names: [String]) -> String {
        zip(names, texts).map { "\($0)=\($1)" }.joined(separator: "|")
    }

    private static func contiguousRuns(
        measurement: LoadedMeasurement, sliceBy: [String]
    ) throws -> [(key: String, rows: Range<Int>)] {
        let columns = try sliceBy.map { name -> [String] in
            let matches = measurement.signals.filter { $0.rawLabel == name }
            guard matches.count == 1, let texts = measurement.cellTexts[matches[0].stableSourceKey] else {
                throw StandardizationRejected(code: "slice_column_missing", detail: "the slicing column '\(name)' is not a numeric column of the file")
            }
            return texts
        }
        var runs: [(key: String, rows: Range<Int>)] = []
        var counts: [String: Int] = [:]
        var start = 0
        func key(_ row: Int) -> String { identity(columns.map { $0[row] }, names: sliceBy) }
        for row in 1...measurement.rowCount {
            if row < measurement.rowCount, key(row) == key(start) { continue }
            let base = key(start)
            let occurrence = (counts[base] ?? 0) + 1
            counts[base] = occurrence
            let name = occurrence == 1 ? base : "\(base)#\(occurrence)"
            runs.append((name, start..<row))
            start = row
        }
        return runs
    }

    /// The rows of one run: values, cell text and the diagnostics that belong to them (row numbers are
    /// renumbered within the run); diagnostics about the whole file go to every run.
    private static func rows(of measurement: LoadedMeasurement, _ range: Range<Int>) -> LoadedMeasurement {
        let signals = measurement.signals.map {
            MeasurementColumn(
                stableSourceKey: $0.stableSourceKey, rawLabel: $0.rawLabel, sourceColumnIndex: $0.sourceColumnIndex,
                values: Array($0.values[range]), sourceUnit: $0.sourceUnit, physicalQuantityID: $0.physicalQuantityID,
                instrumentChannelLabel: $0.instrumentChannelLabel
            )
        }
        let diagnostics: [MeasurementDiagnostic] = measurement.diagnostics.compactMap { diagnostic in
            guard let row = diagnostic.rowIndex else { return diagnostic }
            guard range.contains(row) else { return nil }
            return MeasurementDiagnostic(
                code: diagnostic.code, message: diagnostic.message, columnKey: diagnostic.columnKey, rowIndex: row - range.lowerBound
            )
        }
        return LoadedMeasurement(
            sourceFilePath: measurement.sourceFilePath, format: measurement.format, signals: signals,
            rowCount: range.count, diagnostics: diagnostics, rawMetadata: measurement.rawMetadata,
            cellTexts: measurement.cellTexts.mapValues { Array($0[range]) }
        )
    }

    /// A run cut by fixed conditions must itself be a sweep of the field: a run that is too short or has a
    /// constant sweep axis means the file varies something else (temperature, angle) or was interrupted.
    private static func requireFieldSweep(_ dataset: StandardizedTableDataset, key: String) throws {
        let axis = dataset.columns.first { $0.semantics?.role == .sweepAxis && $0.semantics?.quantity == .externalMagneticField }
        let values: [Double] = (axis?.values ?? []).filter { $0.isFinite }
        guard dataset.rowCount >= minimumSweepRows, let low = values.min(), let high = values.max(), high > low else {
            throw StandardizationRejected(
                code: "not_a_field_sweep",
                detail: "the run '\(key)' has \(dataset.rowCount) row(s) and its field does not sweep (at least \(minimumSweepRows) rows and a changing field are required)"
            )
        }
    }
}
