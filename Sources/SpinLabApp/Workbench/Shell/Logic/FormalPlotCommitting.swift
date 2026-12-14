import Foundation
import SpinLabCore

/// The one commit path of every Workbench formal Plot: retry identity, New / Replace against the
/// Library, and what the user is told afterwards. Each store only says what it analyzed and how to encode it.
@MainActor
protocol FormalPlotCommitting: FormalPlotSaving {
    var saveMessage: String? { get set }
    var openedFormalPlotTarget: FormalPlotReplaceTarget? { get set }
    var isSavingFormalPlot: Bool { get set }
    var pendingFormalPlotSave: (fingerprint: String, operationID: String)? { get set }
}

extension FormalPlotCommitting {
    var openedFormalPlot: FormalPlotReplaceTarget? { openedFormalPlotTarget }

    func commitFormalPlot(
        mode: FormalPlotSaveMode, inputs: [PlotInputRef], fingerprint: String, capturedRoot: URL, rootURL: URL,
        service: LibraryAssetService?, onComplete: (() -> Void)?,
        encode: @escaping @Sendable () throws -> StandardizedDatasetContent
    ) {
        let operationID: String
        if let pending = pendingFormalPlotSave, pending.fingerprint == fingerprint {
            operationID = pending.operationID   // the same request retried: the service resolves it idempotently
        } else {
            operationID = "plot-save-\(UUID().uuidString)"
            pendingFormalPlotSave = (fingerprint, operationID)
        }
        isSavingFormalPlot = true
        saveMessage = nil
        let assetService = service ?? LibraryAssetService(libraryStore: LibraryStore())
        let savedKeys = Set(inputs.map { PlotInputKey(datasetID: $0.datasetID, channelID: $0.channelID) })

        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<PlotCommitResult, Error> in
                do {
                    let content = try encode()
                    switch mode {
                    case .new:
                        return .success(try assetService.publishPlot(
                            content: content, inputs: inputs, operationID: operationID,
                            capturedRootURL: capturedRoot, rootURL: rootURL
                        ))
                    case let .replace(target):
                        let same = Set(target.expectedInputs) == savedKeys
                        return .success(try assetService.updatePlot(
                            plotID: target.plotID, expectedPlotRevision: target.expectedRevision,
                            expectedUpstream: target.expectedInputs, newInputs: inputs,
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
                    expectedInputs: savedKeys.sorted { ($0.datasetID, $0.channelID ?? "") < ($1.datasetID, $1.channelID ?? "") }
                )
                switch mode {
                case .new: self.saveMessage = "Saved a new plot to the Library."
                case .replace: self.saveMessage = "Replaced the plot in the Library."
                }
                onComplete?()
            case let .failure(error):
                var message = error.localizedDescription
                if case .replace = mode { message += " Use New Plot to keep your result." }
                self.saveMessage = message
            }
        }
    }
}

/// A store whose formal Plot is the one figure computed from one Dataset (AFM, RSM).
@MainActor
protocol SingleFigureFormalPlotSaving: FormalPlotCommitting {
    associatedtype Capture
    associatedtype Candidate
    var analysisCapture: Capture? { get }
    /// The computation behind the figure on screen; nil while a render is pending or failed, so an old figure is never saved.
    var latestCandidate: Candidate? { get }
    var isAnalyzing: Bool { get }
}

extension SingleFigureFormalPlotSaving {
    func usesFormalPlotSave(isV2Library: Bool) -> Bool { true }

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
}
