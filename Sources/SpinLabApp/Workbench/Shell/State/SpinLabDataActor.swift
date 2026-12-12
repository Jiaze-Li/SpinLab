import Foundation
import SpinLabCore
import SpinLabDomain

actor SpinLabDataActor: SpinLabDataActing {
    func loadRegistrySnapshot(from xlsxURL: URL, previewRowCount: Int = 10) throws -> SampleRegistrySnapshot {
        let index: XLSXPrefixSampleRegistryIndex
        do {
            index = try XLSXPrefixSampleRegistryIndex(xlsxURL: xlsxURL, previewRowCount: previewRowCount)
        } catch {
            throw AppError.from(error, fallback: "Failed to parse sample registry.")
        }
        return index.snapshot
    }

    func parseLibraryPreview(registryPath: String, settings: LibrarySettings) throws -> LibraryPreviewParseSnapshot {
        guard FileManager.default.fileExists(atPath: registryPath) else {
            throw AppError.notFound("Registry file not found at \(registryPath).")
        }
        let parser = LibraryRegistryParser()
        let result = try parser.parse(xlsxURL: URL(fileURLWithPath: registryPath), settings: settings)
        if result.warnings.contains(where: { $0.severity == .error }) {
            let message = result.warnings
                .first(where: { $0.severity == .error })?
                .message ?? "Failed to parse library preview from registry."
            throw AppError.io(message)
        }
        return LibraryPreviewParseSnapshot(index: result.index, warnings: result.warnings)
    }

    func searchWorkflowMeasurements(settings: LibrarySettings, query: WorkflowSearchQuery, workflowDefinitions: [WorkflowDefinition]) throws -> [WorkflowMeasurementSearchHit] {
        let normalizedPath = settings.rootPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !normalizedPath.isEmpty else {
            throw AppError.validation("Library root path is required for workflow search.")
        }
        let rootURL = URL(fileURLWithPath: normalizedPath, isDirectory: true)
        let useCase = SearchWorkflowMeasurementsUseCase()
        do {
            return try useCase.execute(query: query, settings: settings, libraryRootURL: rootURL, workflowDefinitions: workflowDefinitions)
        } catch {
            throw AppError.from(error, fallback: "Workflow search failed.")
        }
    }

    func lookupSampleNumericDisplay(libraryRootPath: String, sampleKey: String) throws -> [String: String] {
        let index = LibraryStore().loadIndex(from: URL(fileURLWithPath: libraryRootPath, isDirectory: true))
        return Self.numericDisplay(sample: index?.sample(matchingDiskKey: sampleKey), in: index)
    }

    func lookupSampleNumericDisplays(libraryRootPath: String, sampleKeys: [String]) -> [String: [String: String]] {
        guard let index = LibraryStore().loadIndex(from: URL(fileURLWithPath: libraryRootPath, isDirectory: true)) else { return [:] }
        let matched = index.samples(matchingDiskKeys: sampleKeys)
        var batchByID: [String: LibraryBatch] = [:]
        for batch in index.batches where batchByID[batch.id] == nil { batchByID[batch.id] = batch }
        var result: [String: [String: String]] = [:]
        for key in sampleKeys {
            let display = Self.numericDisplay(sample: matched[key], batch: matched[key].flatMap { batchByID[$0.batchId] })
            if !display.isEmpty { result[key] = display }
        }
        return result
    }

    private static func numericDisplay(sample: LibrarySample?, in index: LibraryIndex?) -> [String: String] {
        guard let sample else { return [:] }
        return numericDisplay(sample: sample, batch: index?.batches.first { $0.id == sample.batchId })
    }

    private static func numericDisplay(sample: LibrarySample?, batch: LibraryBatch?) -> [String: String] {
        guard let sample else { return [:] }
        var merged = sample.numericDisplay
        if let batch {
            for (key, value) in batch.numericDisplay { merged[key] = value }
        }
        return merged
    }
}
