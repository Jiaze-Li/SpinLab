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
    /// Opens a workflow's Workbench with one Sample's Datasets selected and runs its analysis once.
    /// Returns a message when nothing could be opened.
    @discardableResult func openWorkbenchForSample(sampleKey: String, workflowID: String) -> String?
    func loadFormalPlotSummaries() -> Result<[FormalPlotSummary], Error>
}
