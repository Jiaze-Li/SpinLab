import Foundation
import SpinLabCore
import SpinLabDomain

/// Revalidate selected Dataset identity and conditions before a sweep reaches either plot computation.
extension WorkflowMeasurementSearchHit {
    var sweepKey: String { inputRef?.datasetID ?? measurementFilePath }

    func resolveSweep(rootPath: String) throws -> ResolvedMeasurement {
        guard case let .datasetV2(dataset, source, sample, _, channels) = inputRef, !rootPath.isEmpty else {
            throw AppError.validation("Select a Dataset in the current Library.")
        }
        let resolved = try LibraryAssetService(libraryStore: LibraryStore()).resolveMeasurementInput(
            datasetID: dataset, expectedSampleUID: sample, rootURL: URL(fileURLWithPath: rootPath)
        )
        guard resolved.identity.sourceID == source, resolved.identity.originalFileName == fileName, !resolved.isSampleTrashed,
              resolved.conditions == conditions, Set(resolved.effectiveChannels?.map(\.id) ?? []) == Set(channels) else {
            throw AppError.validation("The measurement changed. Search again before analysing.")
        }
        return resolved
    }
}

extension ResolvedMeasurement {
    var sweepStem: String { (identity.originalFileName as NSString).deletingPathExtension }

    func sweepTemperature() throws -> Double {
        guard let t = TypedConditionAccessor.temperatureK(conditions: conditions), t.isFinite else {
            throw AppError.validation("A confirmed temperature is required.")
        }
        return t
    }

    func requireFileChannel() throws {
        guard effectiveChannels?.map(\.id) == [measurementFileChannelID] else {
            throw SemanticColumnLookupError.channelNotConfirmed(channelID: measurementFileChannelID)
        }
    }

    /// Only the documented single-device Zurich layout. The declared second header group
    /// sometimes describes columns that were never written. Never accept actual extra groups.
    func zurichSweep(axis: String) throws -> LoadedMeasurement {
        let table = try loaded
        let names = [axis, "1st X", "1st Y", "1st R", "1st Theta", "2nd X", "2nd Y", "2nd R", "2nd Theta", "1st R_H", "Frequency_after"]
        guard table.format == .zurichLVM, table.rawMetadata?.firstColumnHeaderName == axis,
              table.signals.count == names.count, table.rawMetadata?.declaredColumnNames.starts(with: names) == true,
              table.signals.enumerated().allSatisfy({ $0.offset == $0.element.sourceColumnIndex }) else {
            throw SemanticColumnLookupError.unmappedDataset(datasetID: identity.datasetID)
        }
        try requireFileChannel()
        return table
    }

    func sweepOption(_ name: String, read: () throws -> [String]) -> DatasetAnalysisOption {
        var check = DatasetAnalysisOption.Check()
        check.require { $0.signals = try read() }
        return check.option(name, run: "Workbench → \(name) → Analyze")
    }
}
