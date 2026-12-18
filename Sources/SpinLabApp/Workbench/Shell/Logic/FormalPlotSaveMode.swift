import Foundation
import SpinLabCore

/// How the user wants to save the current analysis as a formal Plot.
enum FormalPlotSaveMode: Equatable, Sendable {
    case new
    case replace(FormalPlotReplaceTarget)
}

/// A Plot chosen for replacement, with the revision and inputs observed when it was chosen.
struct FormalPlotReplaceTarget: Equatable, Sendable {
    let plotID: String
    let expectedRevision: Int
    let expectedInputs: [PlotInputKey]
}
