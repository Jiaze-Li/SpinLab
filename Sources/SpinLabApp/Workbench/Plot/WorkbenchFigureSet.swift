import Foundation
import SpinLabDomain

/// One figure per selected file, one of them on screen at a time. Shared by every Workbench whose
/// figure shows a single file (AFM, RSM); the workflow store supplies what a page holds and how it is drawn.
struct WorkbenchFigureSet<Content: Sendable> {
    struct Page: Sendable {
        let hit: WorkflowMeasurementSearchHit
        /// Numeric title values frozen when the files were analyzed.
        let numericDisplay: [String: String]
        /// What was read from the file, or why it could not be read.
        let content: Result<Content, any Error>
        /// A hand-typed title belongs to the file it was typed for; every other setting is shared.
        var titleOverride = ""
    }

    private(set) var pages: [Page] = []
    private(set) var index = 0

    var current: Page? { pages.indices.contains(index) ? pages[index] : nil }

    /// Shows another page, parking the leaving page's title and bringing back the entered page's.
    /// False when there is no such other page.
    mutating func move(to newIndex: Int, titleOverride: inout String) -> Bool {
        guard newIndex != index, pages.indices.contains(newIndex) else { return false }
        pages[index].titleOverride = titleOverride
        index = newIndex
        titleOverride = pages[index].titleOverride
        return true
    }

    /// "sample · file" of the page on screen.
    var currentLabel: String {
        guard let hit = current?.hit else { return "" }
        let file: String
        if case let .datasetV2(_, _, _, originalFileName, _)? = hit.inputRef {
            file = originalFileName
        } else {
            file = URL(fileURLWithPath: hit.measurementFilePath).lastPathComponent
        }
        return "\(hit.sampleBatchAndSubstrate) · \(file)"
    }

    init(pages: [Page] = []) { self.pages = pages }
}

/// What the shared pager above the canvas reads and drives. A store supplies its pages and how the
/// current one is drawn; the paging itself is the default implementation below.
@MainActor
protocol WorkbenchFigurePaging: AnyObject {
    associatedtype FigureContent: Sendable
    var figureSet: WorkbenchFigureSet<FigureContent> { get set }
    var heatmapDisplayState: HeatmapTabRenderState { get set }
    var isAnalyzing: Bool { get }
    var canChangeFigurePage: Bool { get }
    /// Draws the current page's file with the parameters the Workbench has now.
    func showCurrentPage()
}

extension WorkbenchFigurePaging {
    var figurePageCount: Int { figureSet.pages.count }
    var figurePageIndex: Int { figureSet.index }
    var figurePageLabel: String { figureSet.currentLabel }
    var canChangeFigurePage: Bool { !isAnalyzing }

    func showFigurePage(_ index: Int) {
        guard canChangeFigurePage, figureSet.move(to: index, titleOverride: &heatmapDisplayState.titleOverride) else { return }
        showCurrentPage()
    }
}
