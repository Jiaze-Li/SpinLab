import Foundation
import SpinLabCore

/// Outcome of a single render-and-persist cycle.
///
/// Returned by `SaveActiveChartToLibraryUseCase` and workflow stores after persist operations.
/// Surfaces partial failures (chart OK but metric write failed) so the UI can reflect them
/// instead of silently swallowing errors (replaces `try?` pattern — Adj-3).
enum PersistenceOutcome: Sendable {
    case success(trace: WorkbenchRunTraceProjection)
    case partial(trace: WorkbenchRunTraceProjection?, metricError: String)
    case failure(String)

    var trace: WorkbenchRunTraceProjection? {
        switch self {
        case .success(let t): return t
        case .partial(let t, _): return t
        case .failure: return nil
        }
    }
}

// MARK: -

/// A pre-persist correction entered by the user before committing a metric to Library.
///
/// Owned by `AHEWorkspaceStore.pendingMetricOverride`. When non-nil, the stored metric
/// record will contain a `WorkbenchMetricOverrideInfo` with `source = .manual`.
struct WorkbenchMetricOverrideCandidate: Equatable, Sendable {
    /// The corrected value the user wants to store instead of the auto-extracted value.
    var proposedValue: Double
    /// Free-text reason for the correction (shown in future audit UI).
    var reason: String
    /// How this override was produced. Defaults to `.manual` for user-entered corrections.
    var source: OverrideSource
}

// MARK: -

struct PersistMeasurementDataUseCase {
    let writer: AtomicFileWritingCapability
    let pathResolver: LibraryPathResolver

    /// Appends `record` to the sample's `measurement_data.json` and updates `latestIndex`.
    ///
    /// The file is written atomically via `AtomicFileWriter`. If the file does not yet
    /// exist, a fresh `WorkbenchMeasurementDataStore` is created.
    ///
    /// - Important: Condition keys in `record.conditions` must be **canonical** keys,
    ///   not alias keys. `WorkbenchMetricIdentity.makeIdentityKey` normalises (lowercase/trim)
    ///   but does not resolve aliases. The caller is responsible for canonical input (Adj-8).
    func execute(sampleKey: String, record: WorkbenchMetricRecord) throws {
        try LibraryLayoutRouter.requireV1ArtifactWriteAllowed(
            rootURL: pathResolver.libraryRootURL,
            operation: "PersistMeasurementData"
        )
        guard record.sampleKey == sampleKey else {
            throw AppError.validation(
                "sampleKey mismatch: path key '\(sampleKey)' does not match record.sampleKey '\(record.sampleKey)'"
            )
        }
        // Adj-8: condition keys must be canonical (lowercase, trimmed) so that
        // makeIdentityKey produces a stable, collision-free hash. Alias keys must
        // be resolved to canonical form before this point by the caller.
        assert(
            record.conditions.keys.allSatisfy {
                $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            },
            "Adj-8: record.conditions keys must be canonical (lowercase, trimmed). Got: \(record.conditions.keys.sorted())"
        )
        let layout = LibraryArtifactLayout(pathResolver: pathResolver)
        let dataStore = LibraryMeasurementDataStore(layout: layout)
        let absURL = try layout.measurementDataURL(sampleKey: sampleKey)

        var store = try dataStore.loadForMutation(sampleKey: sampleKey)
        store.append(record)
        let encoded = try dataStore.encode(store)
        try writer.write(encoded, to: absURL)
    }
}
