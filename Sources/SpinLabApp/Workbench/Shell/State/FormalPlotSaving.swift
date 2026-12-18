import Foundation

/// Shared by every Workbench workflow that saves formal Plots. The shell shows the two actions
/// for stores that conform and keeps the legacy Save for the rest.
@MainActor
protocol FormalPlotSaving: AnyObject {
    /// Why saving is unavailable right now, or nil when it can proceed.
    func formalPlotUnavailableReason(currentRootURL: URL?, isV2Library: Bool) -> String?
    var formalPlotSaveSubject: FormalPlotSaveSubject? { get }
    var openedFormalPlot: FormalPlotReplaceTarget? { get }
    var isSavingFormalPlot: Bool { get }
    /// Plain-language description of what is being saved, for the Plot Selector's old → new summary.
    var formalPlotSubjectDescription: String { get }
    /// Whether the shell shows the formal Save (and hides the legacy one) for the current result.
    func usesFormalPlotSave(isV2Library: Bool) -> Bool
    func saveFormalPlot(
        mode: FormalPlotSaveMode, currentRootURL: URL?, service: LibraryAssetService?, onComplete: (() -> Void)?
    )
}
