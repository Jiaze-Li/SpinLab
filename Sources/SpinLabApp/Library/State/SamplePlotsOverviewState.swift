import Foundation
import Observation
import SpinLabCore

/// Keeps the sample plot grid, load warning and index freshness in sync.
@MainActor
@Observable
final class SamplePlotsOverviewState {
    enum LoadIssue: Equatable {
        case noLibraryRoot
        case libraryRootMissing
        case indexUnreadable
    }

    private(set) var items: [WorkflowGalleryItem] = []
    private(set) var loadIssue: LoadIssue?
    var lastKnownDiskModDate: Date?
    private var reportedPollFailure: URL?

    func indexChanged(sampleKey: String, rootURL: URL?) -> Bool {
        guard let rootURL else { return false }
        let layout = LibraryArtifactLayout(libraryRootURL: rootURL)
        guard let url = try? layout.resultsIndexURL(sampleKey: sampleKey) else { return false }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            reportedPollFailure = nil
            guard let date = attributes[.modificationDate] as? Date else { return false }
            let previous = lastKnownDiskModDate
            if let previous, previous >= date { return false }
            lastKnownDiskModDate = date
            return previous != nil || items.isEmpty
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return false
        } catch {
            // Polling runs once per second. Report a persistent failure only once.
            if reportedPollFailure != url {
                AppLogger.shared.warning(.library, "Could not check plot index timestamp",
                                         metadata: ["reason": error.localizedDescription])
                reportedPollFailure = url
            }
            return false
        }
    }

    func refresh(
        sampleKey: String, rootURL: URL?, workflowDefinitions: [WorkflowDefinition],
        results: WorkbenchResultsIndex?, plotIndex: MeasurementPlotIndex?, invalidateCache: Bool
    ) {
        guard let rootURL else {
            items = []
            loadIssue = .noLibraryRoot
            return
        }
        if invalidateCache {
            SamplePlotsOverviewService.invalidateMultiSampleCache(for: rootURL)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            items = []
            loadIssue = .libraryRootMissing
            return
        }
        let service = SamplePlotsOverviewService(libraryRootURL: rootURL, workflowDefinitions: workflowDefinitions)
        var issue: LoadIssue?
        items = service.loadPlots(
            for: sampleKey, preloadedResults: results, preloadedPlotIndex: plotIndex,
            onUnreadableIndex: { issue = .indexUnreadable }
        )
        loadIssue = issue
    }
}
