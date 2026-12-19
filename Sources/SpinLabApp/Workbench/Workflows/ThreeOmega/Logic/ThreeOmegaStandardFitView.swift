import Foundation

/// The fit view of the batch figures: the high-field (HFE) lines of every loop, drawn next to it. It is handed to the loop
/// layout as an overlay (`ThreeOmegaStandardFigureSet.FitOverlay`) only when the request asks for the fit view; the layout
/// itself draws no HFE. The lines are the ones `ThreeOmegaLoopExtraction.highField` fits.
enum ThreeOmegaStandardFitView {
    typealias Figures = ThreeOmegaStandardFigureSet
    typealias C = ThreeOmegaStandardFigureContract

    static let overlay: Figures.FitOverlay = { hfeLines(of: $0, name: $1, slot: $2) }

    /// The HFE lines of one sweep as extra lines of a figure (from the field where the fit starts to zero field: the
    /// intercepts are what is extrapolated), and their curve records. Empty when the sweep has no high-field fit.
    static func hfeLines(of sweep: Figures.Sweep, name: String, slot: Int) -> (lines: [ThreeOmegaLoopDrawing.Line], curves: [C.Curve]) {
        guard let lines = sweep.extraction?.lines, let hMax = sweep.field.max(), let hMin = sweep.field.min() else { return ([], []) }
        let positive = [0, hMax], negative = [hMin, 0]
        let yPositive = positive.map { lines.positiveSlope * $0 + lines.positiveIntercept }
        let yNegative = negative.map { lines.negativeSlope * $0 + lines.negativeIntercept }
        let line = ThreeOmegaLoopDrawing.Line(
            label: "\(name) HFE", field: positive + [.nan] + negative, values: yPositive + [.nan] + yNegative, sourceRef: sweep.datasetID,
            colorSlot: slot, lineWidth: 1.2
        )
        func curve(_ branch: String, _ x: [Double], _ y: [Double]) -> C.Curve {
            C.Curve(role: "hfe", label: "\(name) HFE", device: sweep.device, datasetID: sweep.datasetID, revision: sweep.revision,
                    branch: branch, run: nil, x: x, y: y)
        }
        return ([line], [curve("positive", positive, yPositive), curve("negative", negative, yNegative)])
    }
}
