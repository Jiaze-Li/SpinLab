import Foundation
import SpinLabCore
import SpinLabDomain

struct LibraryPreviewParseSnapshot: Sendable {
    let index: LibraryIndex
    let warnings: [LibraryWarning]
}

protocol SpinLabDataActing: Sendable {
    func loadRegistrySnapshot(from xlsxURL: URL, previewRowCount: Int) async throws -> SampleRegistrySnapshot
    func parseLibraryPreview(registryPath: String, settings: LibrarySettings) async throws -> LibraryPreviewParseSnapshot
    func searchWorkflowMeasurements(settings: LibrarySettings, query: WorkflowSearchQuery, workflowDefinitions: [WorkflowDefinition]) async throws -> [WorkflowMeasurementSearchHit]
    func lookupSampleNumericDisplay(libraryRootPath: String, sampleKey: String) async throws -> [String: String]
}
