import CoreXLSX
import Foundation
import SpinLabCore
import SpinLabDomain

/// Runs Registry, Library preview and workflow-search reads off the main thread.
actor SpinLabDataActor: SpinLabDataActing {
    func checkRegistryWorkbook(at xlsxURL: URL) throws {
        let hasWorkbook: Bool
        do {
            hasWorkbook = try XLSXFile(filepath: xlsxURL.path)?.parseWorkbooks().isEmpty == false
        } catch {
            throw AppError.from(error, fallback: "Failed to parse sample registry.")
        }
        guard hasWorkbook else { throw AppError.io("Unable to open XLSX file at \(xlsxURL.path).") }
    }

    func parseLibraryPreview(registryPath: String, settings: LibrarySettings) throws -> LibraryPreviewParseSnapshot {
        guard FileManager.default.fileExists(atPath: registryPath) else {
            throw AppError.notFound("Registry file not found at \(registryPath).")
        }
        let parser = LibraryRegistryParser()
        let result = try parser.parse(xlsxURL: URL(fileURLWithPath: registryPath), settings: settings)
        // Error-level warnings are per-sample registry conflicts: reported, and those keys are left untouched.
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
        lookupSampleNumericDisplays(libraryRootPath: libraryRootPath, sampleKeys: [sampleKey])[sampleKey] ?? [:]
    }

    func lookupSampleNumericDisplays(libraryRootPath: String, sampleKeys: [String]) -> [String: [String: String]] {
        let rootURL = URL(fileURLWithPath: libraryRootPath, isDirectory: true)
        let store = LibraryStore()
        guard let index = store.loadIndex(from: rootURL) else { return [:] }
        let matched = index.samples(matchingDiskKeys: sampleKeys)
        var batchByID: [String: LibraryBatch] = [:]
        for batch in index.batches where batchByID[batch.id] == nil { batchByID[batch.id] = batch }
        var growthRecords: [String: GrowthBatchRecord] = [:]
        for batchID in Set(matched.values.map(\.batchId)) {
            do { growthRecords[batchID] = try store.loadGrowthRecord(batchID: batchID, rootURL: rootURL) } catch {
                AppLogger.shared.error(.library, "Growth records of a Batch could not be read", metadata: ["batch": batchID, "reason": error.localizedDescription])
            }
        }
        var result: [String: [String: String]] = [:]
        for key in sampleKeys {
            guard let sample = matched[key] else { continue }
            let display = GrowthNumericFields.display(sample: sample, batch: batchByID[sample.batchId], record: growthRecords[sample.batchId])
            if !display.isEmpty { result[key] = display }
        }
        return result
    }
}
