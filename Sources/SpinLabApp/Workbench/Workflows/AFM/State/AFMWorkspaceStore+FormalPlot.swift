import Foundation
import SpinLabCore

/// Saves, replaces and reopens the AFM formal Plot, and drafts the automatic-plot preset.
extension AFMWorkspaceStore: SingleFigureFormalPlotSaving {

    var formalPlotSubjectDescription: String {
        let file: String
        if case let .datasetV2(_, _, _, name, _)? = analyzedHit?.inputRef { file = name } else { file = "this measurement" }
        let channel = activeChannel?.displayLabel ?? processingConfiguration.activeChannelID
        let sample = analyzedHit?.sampleKey ?? ""
        return [sample, file, channel].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var formalPlotSaveSubject: FormalPlotSaveSubject? {
        guard let capture = analysisCapture else { return nil }
        let channel = processingConfiguration.activeChannelID
        return FormalPlotSaveSubject(
            inputs: [PlotInputKey(datasetID: capture.datasetID, channelID: channel)],
            sampleUIDs: [capture.sampleUID], workflowLabel: "AFM", openedPlotID: openedFormalPlot?.plotID
        )
    }

    /// Records the user's explicit Open-from-Library target. It is dropped as soon as the Dataset or channel changes.
    func setOpenedFormalPlot(_ target: FormalPlotReplaceTarget?) {
        openedFormalPlotTarget = target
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
        let channelID = candidate.processed.channelID
        // The candidate must be exactly what the controls show now: never pair an old figure with new settings.
        guard candidate.processed.configuration == processingConfiguration, channelID == processingConfiguration.activeChannelID else {
            saveMessage = "The preview is out of date. Wait for it to render, then save."
            return
        }
        let input = PlotInputRef(datasetID: capture.datasetID, channelID: channelID, revision: capture.datasetRevision)
        let title = candidate.display.displayState.titleOverride.isEmpty
            ? (parsedDataset?.title ?? "AFM") : candidate.display.displayState.titleOverride
        let display = heatmapDisplayState
        let sampleUID = capture.sampleUID
        let capturedRoot = URL(fileURLWithPath: capture.libraryRootPath, isDirectory: true)
        let fingerprint = "\(mode)|\(input)|\(candidate.processed.configuration)|\(display)|\(title)"
        commitFormalPlot(
            mode: mode, inputs: [input], fingerprint: fingerprint, capturedRoot: capturedRoot, rootURL: rootURL,
            service: service, onComplete: onComplete
        ) {
            try AFMPlotCodec.encode(
                candidate: candidate, input: input, sampleUIDs: [sampleUID], title: title,
                displayState: display, savedAt: Date(), appVersion: AppVersion.current
            )
        }
    }
}

extension AFMWorkspaceStore {
    /// What the page shows right now as an automatic-plot preset (not applied, off), or nil with no channel open.
    func autoPlotPresetDraft() -> AFMAutoPlotPreset? {
        guard let channel = activeChannel else { return nil }
        var display = heatmapDisplayState
        display.titleOverride = ""
        display.titleTemplate = ""
        return AFMAutoPlotPreset(
            enabled: false, presetVersionID: "",
            channelRule: .init(semanticType: channel.semanticTypeRaw, sourceLabel: channel.sourceLabel),
            surfaceLevel: processingConfiguration.surfaceLevel,
            lineFlattenOrder: processingConfiguration.lineFlattenOrder,
            zeroReference: processingConfiguration.zeroReference,
            displayState: display, scaleBar: scaleBar, globalPlotDefaults: globalPlotDefaults
        )
    }
}
