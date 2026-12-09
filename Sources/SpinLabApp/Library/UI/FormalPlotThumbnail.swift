import AppKit
import SwiftUI

/// How a formal Plot is described in lists (Library assets and the Workbench plot selector).
enum FormalPlotText {
    static func detail(_ plot: FormalPlotSummary) -> String {
        let sample = plot.sampleLabels.isEmpty ? plot.sampleUIDs.joined(separator: ", ") : plot.sampleLabels.joined(separator: ", ")
        return [plot.workflowLabel, sample, plot.fileNames.joined(separator: ", "), plot.channelSummary]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func savedAt(_ plot: FormalPlotSummary) -> String {
        plot.savedAt == .distantPast ? "Saved: unknown" : "Saved " + plot.savedAt.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Stored PNG, loaded on demand so a long list never decodes everything up front.
struct FormalPlotThumbnail: View {
    @AppContext private var appState: any LibraryAppContext
    let plotID: String
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15))
            }
        }
        .frame(width: size, height: size)
        .task(id: plotID) {
            let id = plotID
            let data = await Task.detached { await MainActor.run { appState.formalPlotThumbnail(plotID: id) } }.value
            image = data.flatMap(NSImage.init(data:))
        }
    }
}
