import Foundation
import SpinLabCore
import SpinLabDomain

/// What RSM saves as a formal Plot and how it is encoded.
extension RSMWorkspaceStore: SingleFigureFormalPlotSaving {

    var formalPlotSubjectDescription: String {
        let file: String
        if case let .datasetV2(_, _, _, name, _)? = analyzedHit?.inputRef { file = name } else { file = "this measurement" }
        let sample = analyzedHit?.sampleKey ?? ""
        return [sample, file, activeView.rawValue.uppercased()].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var formalPlotSaveSubject: FormalPlotSaveSubject? {
        guard let capture = analysisCapture else { return nil }
        return FormalPlotSaveSubject(
            inputs: [PlotInputKey(datasetID: capture.datasetID, channelID: measurementFileChannelID)],
            sampleUIDs: [capture.sampleUID], workflowLabel: "RSM", openedPlotID: openedFormalPlot?.plotID
        )
    }

    func saveFormalPlot(
        mode: FormalPlotSaveMode, currentRootURL: URL?, service: LibraryAssetService? = nil, onComplete: (() -> Void)? = nil
    ) {
        guard !isSavingFormalPlot else { return }
        guard let rootURL = currentRootURL,
              let capture = analysisCapture, let candidate = latestCandidate, !isAnalyzing else {
            saveMessage = "Nothing to save yet. Run Analyze first."
            return
        }
        guard candidate.view == activeView else {
            saveMessage = "The preview is out of date. Wait for it to render, then save."
            return
        }
        let input = PlotInputRef(datasetID: capture.datasetID, channelID: measurementFileChannelID, revision: capture.datasetRevision)
        let title = candidate.payload.title.isEmpty
            ? (parsedDataset?.title ?? candidate.view.rawValue.uppercased())
            : candidate.payload.title
        let display = heatmapDisplayState
        let warnings = warningLog.entries.map(\.message)
        let sampleUID = capture.sampleUID
        let capturedRoot = URL(fileURLWithPath: capture.libraryRootPath, isDirectory: true)
        let fingerprint = "\(mode)|\(input)|\(candidate.view.rawValue)|\(display)|\(title)"
        commitFormalPlot(
            mode: mode, inputs: [input], fingerprint: fingerprint, capturedRoot: capturedRoot, rootURL: rootURL,
            service: service, onComplete: onComplete
        ) {
            try RSMPlotCodec.encode(
                candidate: candidate, input: input, sampleUIDs: [sampleUID], title: title,
                displayState: display, warnings: warnings, savedAt: Date(), appVersion: AppVersion.current
            )
        }
    }
}
