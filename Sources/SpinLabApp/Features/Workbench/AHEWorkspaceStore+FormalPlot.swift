import Foundation

/// WP4: AHE is the first non-AFM consumer of the formal Plot save. It reuses `FormalPlotSaving`,
/// `FormalPlotSaveBar`, the Plot Selector and the Library's publish/update/delete paths unchanged;
/// only the content format (`xy_curves_plot_v1`) and the input identity (Dataset + channel) are AHE's.
extension AHEWorkspaceStore {

    /// Binds each curve to the exact Dataset revision and channel it was read from. nil when any curve
    /// has no standard input behind it (path-based or mixed runs cannot be saved as a formal Plot).
    nonisolated static func makeCapture(
        selections: [AHEPlotSelectionItem], ingestion: AHEIngestionResult,
        resolvedInputs: [String: AHEResolvedInput], libraryRootPath: String
    ) -> AHEAnalysisCapture? {
        guard !ingestion.series.isEmpty, !libraryRootPath.isEmpty else { return nil }
        var selectionByIdentity: [String: AHEPlotSelectionItem] = [:]
        for selection in selections {
            selectionByIdentity[BuildAHEResultCandidatesUseCase.seriesIdentityKey(for: selection)] = selection
        }
        var inputs: [PlotInputRef] = []
        var samples: [String: String] = [:]
        var bindings: [XYCurvesPlotCodec.CurveBinding] = []
        for series in ingestion.series {
            guard let identity = series.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey],
                  let selection = selectionByIdentity[identity], selection.inputRef != nil,
                  let resolved = resolvedInputs[selection.inputKey] else { return nil }
            let channel = selection.channel.rawValue
            inputs.append(PlotInputRef(datasetID: resolved.datasetID, channelID: channel, revision: resolved.revision))
            samples[resolved.datasetID] = resolved.sampleUID
            bindings.append(XYCurvesPlotCodec.CurveBinding(
                identityKey: identity, sampleUID: resolved.sampleUID, datasetID: resolved.datasetID, channelID: channel
            ))
        }
        return AHEAnalysisCapture(libraryRootPath: libraryRootPath, inputs: inputs, sampleUIDsByDataset: samples, bindings: bindings)
    }

    /// Loads a stored Plot's effective settings before re-running Analyze on its Datasets. The typed title and
    /// display choices belong to this Plot, so they survive the analysis; the science parameters are restored too.
    func prepareToOpenFormalPlot(
        manifest: XYCurvesPlotCodec.Manifest, target: FormalPlotReplaceTarget, libraryRootPath: String
    ) {
        lastLibraryRootPath = libraryRootPath
        minGapFraction = manifest.science.minGapFraction
        tabs.showPlotGrid = manifest.showPlotGrid
        tabs.legendAnchor = manifest.legendAnchor
        tabs.chartStyleOverrides = manifest.chartStyleOverrides
        tabs.restoreStates([AHEWorkbenchTab.ahe.rawValue: manifest.display]) { AHEWorkbenchTab(rawValue: $0) }
        openedFormalPlotTarget = target
    }

    func setOpenedFormalPlot(_ target: FormalPlotReplaceTarget?) {
        openedFormalPlotTarget = target
    }
}

extension AHEWorkspaceStore: FormalPlotSaving {

    var formalPlotSaveMessage: String? { saveMessage }

    func usesFormalPlotSave(isV2Library: Bool) -> Bool { isV2Library && analysisCapture != nil }

    var formalPlotSubjectDescription: String {
        let names = Set(analysisCapture?.inputs.map(\.datasetID) ?? []).count
        let channels = Set(analysisCapture?.inputs.map(\.channelID) ?? []).sorted().joined(separator: ", ")
        let samples = lastRenderedSampleKeys.joined(separator: ", ")
        return [samples, "\(names) file(s)", channels].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var formalPlotSaveSubject: FormalPlotSaveSubject? {
        guard let capture = analysisCapture else { return nil }
        return FormalPlotSaveSubject(
            inputs: Set(capture.inputs.map { PlotInputKey(datasetID: $0.datasetID, channelID: $0.channelID) }),
            sampleUIDs: Set(capture.sampleUIDsByDataset.values), workflowLabel: "AHE",
            openedPlotID: openedFormalPlotTarget?.plotID
        )
    }

    var openedFormalPlot: FormalPlotReplaceTarget? { openedFormalPlotTarget }

    func formalPlotUnavailableReason(currentRootURL: URL?, isV2Library: Bool) -> String? {
        guard isV2Library, currentRootURL != nil else {
            return "Saving a plot needs a standard (V2) Library. Migrate this Library first."
        }
        if LibraryWriteLease.shared.isReadOnly { return LibraryWriteLease.readOnlyMessage }
        guard analysisCapture != nil else {
            return "Open measurements from the standard Library and run Analyze to save a plot."
        }
        guard !isPlotRendering else { return "Analysis is still running." }
        guard !isDisplayRendering, tabs.activeImageData != nil, tabs.activeManifestPayload != nil else {
            return "The preview is out of date. Wait for it to render, then save."
        }
        return nil
    }

    func saveFormalPlot(
        mode: FormalPlotSaveMode, currentRootURL: URL?, service: LibraryAssetService? = nil, onComplete: (() -> Void)? = nil
    ) {
        guard !isSavingFormalPlot else { return }
        guard let rootURL = currentRootURL, let capture = analysisCapture, !isPlotRendering, !isDisplayRendering,
              let png = tabs.activeImageData, let payload = tabs.activeManifestPayload else {
            saveMessage = "Nothing to save yet. Run Analyze first."
            return
        }
        // Only the curves actually in the figure are inputs; align each with the Dataset/channel it came from.
        var bindings: [XYCurvesPlotCodec.CurveBinding] = []
        for curve in payload.series {
            guard let identity = curve.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey],
                  let binding = capture.bindings.first(where: { $0.identityKey == identity }) else {
                saveMessage = "A curve in the figure cannot be traced to its data, so the plot was not saved."
                return
            }
            bindings.append(binding)
        }
        let revisionByKey = Dictionary(
            capture.inputs.map { (PlotInputKey(datasetID: $0.datasetID, channelID: $0.channelID), $0.revision) },
            uniquingKeysWith: { first, _ in first }
        )
        var inputs: [PlotInputRef] = []
        var seen = Set<PlotInputKey>()
        for binding in bindings {
            let key = PlotInputKey(datasetID: binding.datasetID, channelID: binding.channelID)
            guard seen.insert(key).inserted, let revision = revisionByKey[key] else { continue }
            inputs.append(PlotInputRef(datasetID: binding.datasetID, channelID: binding.channelID, revision: revision))
        }
        guard !inputs.isEmpty else { saveMessage = "Nothing to save yet. Run Analyze first."; return }

        let display = tabs.activeState
        let science = XYCurvesPlotCodec.ScienceParameters(
            methodID: "ahe_ordinary_hall_linear_v1", fieldUnit: fieldDisplayUnit, minGapFraction: minGapFraction
        )
        let savedTitle = display.titleOverride.isEmpty ? payload.title : display.titleOverride
        let channelSummary = Set(inputs.map(\.channelID)).sorted().joined(separator: ", ")
        let sampleUIDs = capture.sampleUIDsByDataset
        let series = payload.series
        let xLabel = payload.axisMapping.xField, yLabel = payload.axisMapping.yField
        let showGrid = tabs.showPlotGrid, anchor = tabs.legendAnchor
        let styleOverrides = tabs.chartStyleOverrides, globals = globalPlotDefaults
        let capturedRoot = URL(fileURLWithPath: capture.libraryRootPath, isDirectory: true)
        let fingerprint = "\(mode)|\(inputs)|\(science)|\(display)|\(savedTitle)|\(styleOverrides)|\(showGrid)"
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
                    let content = try XYCurvesPlotCodec.encode(
                        series: series, bindings: bindings, inputs: inputs, sampleUIDsByDataset: sampleUIDs, png: png,
                        title: savedTitle, resolvedTitle: savedTitle, xAxisLabel: xLabel, yAxisLabel: yLabel,
                        science: science, display: display, showPlotGrid: showGrid, legendAnchor: anchor,
                        chartStyleOverrides: styleOverrides, globalPlotDefaults: globals,
                        workflowID: "ahe", workflowLabel: "AHE", channelSummary: channelSummary,
                        savedAt: Date(), appVersion: AppVersion.current
                    )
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
