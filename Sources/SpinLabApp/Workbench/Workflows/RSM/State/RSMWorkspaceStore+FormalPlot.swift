import Foundation
import SpinLabCore
import SpinLabDomain

extension RSMWorkspaceStore: FormalPlotSaving {

    func usesFormalPlotSave(isV2Library: Bool) -> Bool { true }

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

    func formalPlotUnavailableReason(currentRootURL: URL?, isV2Library: Bool) -> String? {
        guard isV2Library, currentRootURL != nil else {
            return "Saving a plot needs a standard (V2) Library. Migrate this Library first."
        }
        if LibraryWriteLease.shared.isReadOnly { return LibraryWriteLease.readOnlyMessage }
        guard analysisCapture != nil else {
            return "Open a measurement from the standard Library and run Analyze to save a plot."
        }
        guard !isAnalyzing else { return "Analysis is still running." }
        guard latestCandidate != nil else { return "The preview is out of date. Wait for it to render, then save." }
        return nil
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
        let operationID: String
        if let pending = pendingFormalPlotSave, pending.fingerprint == fingerprint {
            operationID = pending.operationID
        } else {
            operationID = "plot-save-\(UUID().uuidString)"
            pendingFormalPlotSave = (fingerprint, operationID)
        }
        isSavingFormalPlot = true
        saveMessage = nil
        let assetService = service ?? LibraryAssetService(libraryStore: LibraryStore())

        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<PlotCommitResult, Error> in
                do {
                    let content = try RSMPlotCodec.encode(
                        candidate: candidate, input: input, sampleUIDs: [sampleUID], title: title,
                        displayState: display, warnings: warnings, savedAt: Date(), appVersion: AppVersion.current
                    )
                    switch mode {
                    case .new:
                        return .success(try assetService.publishPlot(
                            content: content, inputs: [input], operationID: operationID,
                            capturedRootURL: capturedRoot, rootURL: rootURL
                        ))
                    case let .replace(target):
                        let same = Set(target.expectedInputs) == [PlotInputKey(datasetID: input.datasetID, channelID: input.channelID)]
                        return .success(try assetService.updatePlot(
                            plotID: target.plotID, expectedPlotRevision: target.expectedRevision,
                            expectedUpstream: target.expectedInputs, newInputs: [input],
                            mode: same ? .sameSet : .manualSwap, content: content, operationID: operationID,
                            capturedRootURL: capturedRoot, rootURL: rootURL
                        ))
                    }
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            self.isSavingFormalPlot = false
            switch outcome {
            case let .success(result):
                self.pendingFormalPlotSave = nil
                self.openedFormalPlotTarget = FormalPlotReplaceTarget(
                    plotID: result.plotID, expectedRevision: result.revision,
                    expectedInputs: [PlotInputKey(datasetID: input.datasetID, channelID: input.channelID)]
                )
                switch mode {
                case .new: self.saveMessage = "Saved a new plot to the Library."
                case .replace: self.saveMessage = "Replaced the plot in the Library."
                }
                onComplete?()
            case let .failure(error):
                var message = error.localizedDescription
                if case .replace = mode {
                    message += " Use New Plot to keep your result."
                }
                self.saveMessage = message
            }
        }
    }
}
