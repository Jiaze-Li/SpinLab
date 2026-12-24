import Foundation
import SpinLabCore
import SpinLabDomain

struct LibraryPreviewParseSnapshot: Sendable {
    let index: LibraryIndex
    let warnings: [LibraryWarning]
}

protocol SpinLabDataActing: Sendable {
    /// Throws when the file cannot be opened as a workbook.
    func checkRegistryWorkbook(at xlsxURL: URL) async throws
    func parseLibraryPreview(registryPath: String, settings: LibrarySettings) async throws -> LibraryPreviewParseSnapshot
    func searchWorkflowMeasurements(settings: LibrarySettings, query: WorkflowSearchQuery, workflowDefinitions: [WorkflowDefinition]) async throws -> [WorkflowMeasurementSearchHit]
    func lookupSampleNumericDisplay(libraryRootPath: String, sampleKey: String) async throws -> [String: String]
    /// The numeric display of many Samples from one read of the Library index. A key with no display is absent.
    func lookupSampleNumericDisplays(libraryRootPath: String, sampleKeys: [String]) async -> [String: [String: String]]
}

extension SpinLabDataActing {
    /// One lookup per key; an implementation that can read the index once overrides this.
    func lookupSampleNumericDisplays(libraryRootPath: String, sampleKeys: [String]) async -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        for key in sampleKeys {
            do {
                let display = try await lookupSampleNumericDisplay(libraryRootPath: libraryRootPath, sampleKey: key)
                if !display.isEmpty { result[key] = display }
            } catch {
                AppLogger.shared.error(.library, "numericDisplay lookup failed", metadata: ["sampleKey": key, "reason": error.localizedDescription])
            }
        }
        return result
    }
}
