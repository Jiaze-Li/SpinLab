import Foundation
import SpinLabCore
import SpinLabDomain

/// Stateless selection builder and default V2 standard-input resolver for AHE runs.
enum AHESelectionBuilder {
    static func buildSelections(fromSelectedHits hits: [WorkflowMeasurementSearchHit]) -> (selections: [AHEPlotSelectionItem], warnings: [String]) {
        var selections: [AHEPlotSelectionItem] = []
        var warnings: [String] = []
        for hit in hits {
            let channels: [AHEChannel]
            if hit.inputRef != nil {
                // A standard input never defaults to ch1: only the channels confirmed for the owning Sample count.
                let mapped = hit.channels.compactMap { AHEChannel(rawValue: $0.lowercased()) }
                guard !mapped.isEmpty else {
                    warnings.append(
                        "Skipped [\(hit.sampleKey)]: no channel is confirmed for this Sample in this file. Add the channels from the Library first."
                    )
                    continue
                }
                channels = mapped
            } else if hit.channels.isEmpty {
                channels = [.ch1]
            } else {
                let mapped = hit.channels.compactMap { AHEChannel(rawValue: $0.lowercased()) }
                channels = mapped.isEmpty ? [.ch1] : mapped
            }
            for ch in channels {
                selections.append(AHEPlotSelectionItem(
                    sampleKey: hit.sampleKey,
                    sourceFilePath: hit.measurementFilePath,
                    channel: ch,
                    conditions: hit.conditions,
                    workflowID: hit.workflowID,
                    sampleSubstrate: hit.sampleSubstrate,
                    batchID: hit.batchID,
                    hitID: hit.id,
                    inputRef: hit.inputRef
                ))
            }
        }
        return (selections, warnings)
    }

    /// Default read of a standard Dataset for AHE: through the Library's single input seam, then only a
    /// confirmed AHE measurement qualifies. Ownership, revision, and semantic columns are verified by the consumer.
    nonisolated static func defaultStandardInputResolver(rootPath: String) -> IngestAHESelectionsUseCase.StandardInputResolver {
        return { ref in
            guard case let .datasetV2(datasetID, _, sampleUID, _, _) = ref else { throw LibraryAssetError.v2Required }
            guard !rootPath.isEmpty else { throw LibraryAssetError.v2Required }
            let service = LibraryAssetService(libraryStore: LibraryStore())
            let resolved = try service.resolveMeasurementInput(
                datasetID: datasetID, expectedSampleUID: sampleUID, rootURL: URL(fileURLWithPath: rootPath, isDirectory: true)
            )
            if resolved.isSampleTrashed {
                throw LibraryAssetError.ownershipViolation("the owning sample of '\(datasetID)' is in the Trash")
            }
            guard WorkflowKey.ahe.matches(resolved.workflowID) else {
                throw LibraryAssetError.invalidPayload("this file is not confirmed as an AHE measurement")
            }
            return resolved
        }
    }
}
