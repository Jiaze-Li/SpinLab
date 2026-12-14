import AppKit
import SwiftUI

/// How a formal Plot is described in lists (Library assets and the Workbench plot selector).
enum FormalPlotText {
    static func detail(_ plot: FormalPlotSummary) -> String {
        let sample = plot.sampleLabels.joined(separator: ", ")
        return [plot.workflowLabel, sample, plot.fileNames.joined(separator: ", "), plot.channelSummary]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func savedAt(_ plot: FormalPlotSummary) -> String {
        guard plot.savedAt != .distantPast else { return "Saved: unknown" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "Saved " + formatter.string(from: plot.savedAt)
    }
}

/// Stored PNG, loaded on demand so a long list never decodes everything up front.
struct FormalPlotThumbnail: View {
    @AppContext private var appState: any LibraryAppContext
    let plotID: String
    var size: CGFloat? = nil
    @State private var unavailable = false
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else if unavailable {
                Label("Preview unavailable", systemImage: "exclamationmark.triangle")
                    .font(WorkbenchUIStyle.controlHintFont)
                    .foregroundStyle(.orange)
            } else {
                ProgressView()
            }
        }
        .frame(width: size, height: size)
        .task(id: plotID) {
            guard !Task.isCancelled else { return }
            image = appState.formalPlotThumbnail(plotID: plotID).flatMap(NSImage.init(data:))
            unavailable = image == nil
        }
    }
}
