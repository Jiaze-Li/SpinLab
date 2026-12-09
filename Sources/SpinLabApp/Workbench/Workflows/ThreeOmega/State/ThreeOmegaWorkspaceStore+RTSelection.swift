import Foundation
import SpinLabDomain

@MainActor
extension ThreeOmegaWorkspaceStore {

    func updateRTQuery(_ newValue: String) {
        rtQuery = newValue
        persistRTQuery()
    }


    func persistRTQuery() {
        UserDefaults.standard.set(rtQuery, forKey: Self.rtQueryDefaultsKey)
    }


    func selectRTHit(_ hit: WorkflowMeasurementSearchHit) {
        // One RT curve is used. A file with several confirmed channels is never read "first channel wins".
        if hit.inputRef != nil, hit.channels.count > 1 {
            rtSearchResults = []
            showRTPopover = false
            pendingSaveQuestion = ThreeOmegaSaveQuestion(
                title: "Which channel of this RT file?",
                message: "The file has \(hit.channels.count) channels; Rxx(T) is read from one of them.",
                choices: hit.channels.map { channel in
                    ThreeOmegaSaveQuestion.Choice(title: channel) { [weak self] in
                        var chosen = hit
                        chosen.channels = [channel]
                        self?.selectRTHit(chosen)
                    }
                })
            return
        }
        selectedRTHit = hit
        rtSearchResults = []
        showRTPopover = false
        launchRTAnalysis(for: hit)
    }

    func launchRTAnalysis(for hit: WorkflowMeasurementSearchHit) {
        isAnalyzingRT = true
        rtAnalysisMessage = nil
        cachedRTResult = nil
        let useCase = AnalyzeRTWorkflowUseCase()
        let capturedWorkflowID = workflowID
        let resolver = standardResolverFactory?(lastLibraryRootPath) ?? Self.libraryResolver(rootPath: lastLibraryRootPath)
        Task { [weak self] in
            guard let self else { return }
            let result = await Task.detached(priority: .userInitiated) {
                guard hit.inputRef != nil else { return useCase.execute(hit: hit, workflowID: capturedWorkflowID) }
                // Exactly one channel reaches here (see `selectRTHit`); nothing else is substituted.
                return useCase.executeStandard(hit: hit, workflowID: capturedWorkflowID, resolve: resolver)[0]
            }.value
            await MainActor.run {
                self.cachedRTResult = result
                self.ingestionResult?.rtResult = ThreeOmegaRTResult(
                    device: result.device,
                    temperatureK: result.temperatureK,
                    rxx: result.rxx,
                    sourceFilePath: result.sourceFilePath,
                    channelID: result.channelID
                )
                self.isAnalyzingRT = false
                self.rtAnalysisMessage = result.warnings.isEmpty ? nil : result.warnings.joined(separator: " | ")
                self.refreshTransportDerivedPlots(reason: "RT analysis completed")
                self._rerenderRTCurveTab()
            }
        }
    }


    func clearRTSelection() {
        selectedRTHit = nil
        cachedRTResult = nil
        ingestionResult?.rtResult = nil
        isAnalyzingRT = false
        rtAnalysisMessage = nil
        refreshTransportDerivedPlots(reason: "RT selection cleared")
        _rerenderRTCurveTab()
    }


    /// Applies a pre-built hit from background restoration. Called by WorkbenchFeatureStore.
    func applyRestoredRTHit(_ hit: WorkflowMeasurementSearchHit) {
        selectRTHit(hit)
        pendingRTSidecarPath = nil
    }


    /// Clears pending restore (called when restore fails).
    func clearPendingRTRestore() {
        pendingRTSidecarPath = nil
    }


    /// Parses a sidecar file and rebuilds a lightweight hit. Runs off MainActor.
    nonisolated static func rebuildRTHit(
        fromSidecarPath sidecarPath: String,
        workflowID: String,
        relatedRTWorkflowID: String?,
        fileManager: FileManager = .default,
        sidecarReader: any LibrarySidecarReaderCapability = LibrarySidecarReader()
    ) -> WorkflowMeasurementSearchHit? {
        let fm = fileManager
        guard fm.fileExists(atPath: sidecarPath) else { return nil }

        let suffix = ".spinlab.json"
        guard sidecarPath.hasSuffix(suffix) else { return nil }
        let baseName = String(sidecarPath.dropLast(suffix.count))
        guard fm.fileExists(atPath: baseName) else { return nil }

        guard case .success(let sidecar) = sidecarReader.loadSidecar(atPath: sidecarPath) else { return nil }

        let wfID = sidecar.resolvedWorkflow
        guard wfID == workflowID || wfID == relatedRTWorkflowID else { return nil }

        return WorkflowMeasurementSearchHit(
            sidecarPath: sidecarPath,
            measurementFilePath: baseName,
            sourceFilePath: sidecar.sourceFilePath,
            workflowID: sidecar.resolvedWorkflow,
            workflowDisplayName: sidecar.workflowDisplayName,
            workflowCanonicalID: wfID,
            batchID: "",
            sampleKey: "",
            sampleSubstrate: "",
            conditions: sidecar.effectiveConditions,
            channels: sidecar.channels,
            appliedAt: sidecar.appliedAt
        )
    }
}
