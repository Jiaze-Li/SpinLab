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
    func loadFormalPlotSummaries() -> Result<[FormalPlotSummary], Error>
    func formalPlotThumbnail(plotID: String) -> Data?
}
