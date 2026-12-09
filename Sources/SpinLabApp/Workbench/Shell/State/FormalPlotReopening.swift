import Foundation

/// A Workbench store that restores a stored Plot by selecting its Datasets and running Analyze again.
@MainActor
protocol FormalPlotReopening: AnyObject {
    var workflowID: String { get }
    func prepareToOpenFormalPlot(manifest: XYCurvesPlotCodec.Manifest, target: FormalPlotReplaceTarget, libraryRootPath: String)
    func runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot)
}
extension RTWorkspaceStore: FormalPlotReopening {}
extension ThreeOmegaWorkspaceStore: FormalPlotReopening {}
