import Foundation
import SpinLabDomain

/// What the current RSM analysis read from the Library at its single controlled read point.
/// Formal Plot commits re-check these against the live Library; none of it comes from paths or UI state.
struct RSMAnalysisCapture: Equatable, Sendable {
    let libraryRootPath: String
    let datasetID: String
    let datasetRevision: Int
    let sampleUID: String
}

/// What one selected RSM file yields: the loaded scan, any read warnings, and its V2 capture when from a standard Dataset.
struct RSMFigureInput: Sendable {
    let measurement: LoadedMeasurement
    let warnings: [String]
    let capture: RSMAnalysisCapture?

    /// Reads an RSM measurement from either a standard (V2) Dataset via `resolveMeasurementInput`
    /// or a legacy file path via `RSMTextLoader`.
    static func load(
        inputRef: WorkbenchInputRef?,
        filePath: String,
        libraryRootPath: String
    ) throws -> RSMFigureInput {
        guard let ref = inputRef else {
            return RSMFigureInput(
                measurement: try RSMTextLoader().load(fileURL: URL(fileURLWithPath: filePath)),
                warnings: [],
                capture: nil
            )
        }
        guard case let .datasetV2(datasetID, _, sampleUID, _, _) = ref, !libraryRootPath.isEmpty else {
            throw LibraryAssetError.v2Required
        }
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let resolved = try service.resolveMeasurementInput(
            datasetID: datasetID,
            expectedSampleUID: sampleUID,
            rootURL: URL(fileURLWithPath: libraryRootPath, isDirectory: true)
        )
        if resolved.isSampleTrashed {
            throw LibraryAssetError.ownershipViolation("the owning sample of '\(datasetID)' is in the Trash")
        }
        guard resolved.workflowID?.lowercased() == WorkflowKey.rsm.rawValue else {
            throw LibraryAssetError.invalidPayload("this file is not confirmed as an RSM measurement")
        }
        var warnings: [String] = []
        switch resolved.sourceAvailability {
        case .available: break
        case .missing:
            warnings.append("The original source file payload is missing; the standard dataset is still readable.")
        case let .corrupt(reason):
            warnings.append("The original source file payload is damaged (\(reason)); the standard dataset is still readable.")
        }
        let capture = RSMAnalysisCapture(
            libraryRootPath: libraryRootPath,
            datasetID: resolved.identity.datasetID,
            datasetRevision: resolved.identity.revision,
            sampleUID: resolved.identity.sampleUID
        )
        return RSMFigureInput(measurement: try resolved.loaded, warnings: warnings, capture: capture)
    }
}
