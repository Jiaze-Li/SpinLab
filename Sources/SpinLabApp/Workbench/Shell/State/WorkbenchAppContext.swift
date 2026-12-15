import Foundation

/// What the Workbench area needs from the running app. App implements it; Workbench never names App's types.
@MainActor
protocol WorkbenchAppContext: AnyObject {
    var workbench: WorkbenchFeatureStore { get }
    var library: LibraryFeatureStore { get }
    var isV2LibraryLayout: Bool { get }
    var v2LibraryRootURL: URL? { get }
    func scheduleInteractionSnapshotFlush(source: String)
    func libraryResultContext() -> (service: LibraryResultService, rootURL: URL)?
    func refreshLibraryAfterResultChange()
    /// Navigates to the Workbench page of a workflow.
    func showWorkbenchWorkflow(id: String)
    func loadFormalPlotSummaries(sampleUID: String?) -> Result<[FormalPlotSummary], Error>
}
