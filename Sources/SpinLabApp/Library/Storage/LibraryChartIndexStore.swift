import Foundation
import SpinLabCore

/// Explicit read status for audit-grade index loads. Unlike the fail-soft and
/// strict loaders, audit callers must be able to tell "nothing here" apart from
/// "something here we could not read" — collapsing both to nil/empty is the
/// exact bug this type exists to prevent (corrupt index → orphan misclassification).
enum LibraryIndexReadStatus<T> {
    case ok(T)
    case missing
    case corrupt
}

/// Sole owner of `results_index.json` / `measurement_plot_index.json` codec,
/// canonical encoder/decoder configuration, and missing-vs-corrupt read policy.
/// - destructive:    missing → nil,        corrupt → throw
/// - audit:          `.ok` / `.missing` / `.corrupt`
struct LibraryChartIndexStore {
    let layout: LibraryArtifactLayout

    private static let encoder = LibraryJSON.encoder()

    private static let decoder = LibraryJSON.decoder()

    // MARK: - Encoding

    func encodeResultsIndex(_ index: WorkbenchResultsIndex) throws -> Data {
        try Self.encoder.encode(index)
    }

    func encodePlotIndex(_ index: MeasurementPlotIndex) throws -> Data {
        try Self.encoder.encode(index)
    }

    // MARK: - Fail-soft loads (Load*UseCase contract: missing/corrupt/unsupported-schema → nil)

    func loadResultsIndexFailSoft(sampleKey: String) -> WorkbenchResultsIndex? {
        guard let url = try? layout.resultsIndexURL(sampleKey: sampleKey) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let nsErr = error as NSError
            if nsErr.domain != NSCocoaErrorDomain || nsErr.code != NSFileReadNoSuchFileError {
                fputs("[SpinLab] LibraryChartIndexStore: results_index read error for \(sampleKey): \(error)\n", stderr)
            }
            return nil
        }
        guard let index = try? Self.decoder.decode(WorkbenchResultsIndex.self, from: data) else {
            fputs("[SpinLab] LibraryChartIndexStore: results_index decode failed for \(sampleKey)\n", stderr)
            return nil
        }
        guard index.schemaVersion == 1 else {
            fputs("[SpinLab] LibraryChartIndexStore: unsupported results_index schema v\(index.schemaVersion) for \(sampleKey)\n", stderr)
            return nil
        }
        return index
    }

    func loadPlotIndexFailSoft(sampleKey: String) -> MeasurementPlotIndex? {
        guard let url = try? layout.measurementPlotIndexURL(sampleKey: sampleKey) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let nsErr = error as NSError
            if nsErr.domain != NSCocoaErrorDomain || nsErr.code != NSFileReadNoSuchFileError {
                fputs("[SpinLab] LibraryChartIndexStore: measurement_plot_index read error for \(sampleKey): \(error)\n", stderr)
            }
            return nil
        }
        guard let index = try? Self.decoder.decode(MeasurementPlotIndex.self, from: data) else {
            fputs("[SpinLab] LibraryChartIndexStore: measurement_plot_index decode failed for \(sampleKey)\n", stderr)
            return nil
        }
        guard index.schemaVersion == 1 else {
            fputs("[SpinLab] LibraryChartIndexStore: unsupported measurement_plot_index schema v\(index.schemaVersion) for \(sampleKey)\n", stderr)
            return nil
        }
        return index
    }

    // MARK: - Strict loads (destructive path: missing → nil, corrupt/unsupported schema → throw)

    /// Returns the decoded index plus its raw bytes (needed by destructive callers
    /// to build a rollback write entry), or nil if the file does not exist.
    /// Throws if the file exists but cannot be decoded, or decodes to an unsupported
    /// schemaVersion — a destructive operation must never silently rewrite a future
    /// schema's data using the current model, and must never treat either case as empty.
    func loadResultsIndexStrict(sampleKey: String) throws -> (index: WorkbenchResultsIndex, rawData: Data)? {
        let url = try layout.resultsIndexURL(sampleKey: sampleKey)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let index = try? Self.decoder.decode(WorkbenchResultsIndex.self, from: data) else {
            throw AppError.io("results_index corrupt at \(url.path)")
        }
        guard index.schemaVersion == 1 else {
            throw AppError.io("results_index unsupported schema v\(index.schemaVersion) at \(url.path)")
        }
        return (index, data)
    }

    func loadPlotIndexStrict(sampleKey: String) throws -> (index: MeasurementPlotIndex, rawData: Data)? {
        let url = try layout.measurementPlotIndexURL(sampleKey: sampleKey)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let index = try? Self.decoder.decode(MeasurementPlotIndex.self, from: data) else {
            throw AppError.io("measurement_plot_index corrupt at \(url.path)")
        }
        guard index.schemaVersion == 1 else {
            throw AppError.io("measurement_plot_index unsupported schema v\(index.schemaVersion) at \(url.path)")
        }
        return (index, data)
    }

    // MARK: - Audit loads (.ok / .missing / .corrupt)

    /// Explicit tri-state read for audit. A corrupt index must never be treated as
    /// "empty" — doing so causes real chart files referenced by that index to be
    /// misclassified as orphans and become destructive-delete candidates.
    func loadResultsIndexForAudit(sampleKey: String) -> LibraryIndexReadStatus<WorkbenchResultsIndex> {
        // Path resolution failure means we cannot even determine whether an index
        // exists — that is a "cannot confirm" outcome, not "confirmed absent". Fail
        // closed as `.corrupt` so callers do not misclassify this sample's charts as
        // orphans; `.missing` is reserved for a resolved path with no file present.
        guard let url = try? layout.resultsIndexURL(sampleKey: sampleKey) else { return .corrupt }
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .corrupt }
        guard let index = try? Self.decoder.decode(WorkbenchResultsIndex.self, from: data) else { return .corrupt }
        return .ok(index)
    }

    // MARK: - Storage-level mutation helpers

    func removingReference(_ target: WorkbenchResultReference, from index: WorkbenchResultsIndex, updatedAt: Date) -> WorkbenchResultsIndex {
        var mutated = index
        mutated.references.removeAll { $0.matchesDeletionTarget(target) }
        mutated.updatedAt = updatedAt
        return mutated
    }

    func removingChartKeys(_ keys: Set<String>, from plotIndex: MeasurementPlotIndex, updatedAt: Date) -> MeasurementPlotIndex {
        var mutated = plotIndex
        mutated.entries = plotIndex.entries
            .mapValues { keys.isEmpty ? $0 : $0.filter { !keys.contains($0) } }
            .filter { !$0.value.isEmpty }
        mutated.updatedAt = updatedAt
        return mutated
    }
}
