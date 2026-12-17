import Foundation
import SpinLabDomain

// MARK: - Standard Dataset analysis capture

/// What the current analysis read from the Library at its single controlled read point. Later commits
/// (Task 6 batch 2) re-check these against the live Library; none of it comes from paths or UI state.
struct AFMAnalysisCapture: Equatable, Sendable {
    let libraryRootPath: String
    let datasetID: String
    let datasetRevision: Int
    let sourceID: String
    let sampleUID: String
}

/// Controlled Library read for one standard Dataset.
typealias StandardDatasetLoader = @Sendable (_ datasetID: String, _ rootURL: URL) throws -> AnalysisDatasetContext<CanonicalAFMDataset>

/// What one selected file yields: the dataset the computation takes, and where it came from.
struct AFMFigureInput: Sendable {
    let dataset: CanonicalAFMDataset
    let warnings: [String]
    let capture: AFMAnalysisCapture?

    static func load(
        hit: WorkflowMeasurementSearchHit, libraryRootPath: String, loader: StandardDatasetLoader
    ) throws -> AFMFigureInput {
        guard let ref = hit.inputRef else {
            let output = try AFMInputAdapter.load(fileURL: URL(fileURLWithPath: hit.measurementFilePath))
            return AFMFigureInput(dataset: output.dataset, warnings: output.warnings, capture: nil)
        }
        // Standard Dataset: one controlled read, never the raw parser (Task 6 §2.6-B).
        guard !libraryRootPath.isEmpty else { throw LibraryAssetError.v2Required }
        let context = try loader(ref.datasetID, URL(fileURLWithPath: libraryRootPath, isDirectory: true))
        if context.isSampleTrashed {
            throw LibraryAssetError.ownershipViolation("the owning sample of '\(context.datasetID)' is in the Trash")
        }
        var warnings: [String] = []
        switch context.sourceAvailability {
        case .available: break
        case .missing: warnings.append("The original source file payload is missing; the standard dataset is still readable.")
        case let .corrupt(reason): warnings.append("The original source file payload is damaged (\(reason)); the standard dataset is still readable.")
        }
        return AFMFigureInput(dataset: context.dataset, warnings: warnings, capture: AFMAnalysisCapture(
            libraryRootPath: libraryRootPath, datasetID: context.datasetID, datasetRevision: context.revision,
            sourceID: context.sourceID, sampleUID: context.sampleUID
        ))
    }
}
// cloud-test runner check
