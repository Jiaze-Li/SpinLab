import Foundation
import SpinLabDomain

/// Runs the 3ω analysis: ingests the selection, renders the plots and records the run trace.
@MainActor
extension ThreeOmegaWorkspaceStore {
    // MARK: - Analysis

    /// Parse all selected files, fit RAHE/Hc, render tabs 1–5. `selectedHitsSnapshot` is captured once by the
    /// caller before this run starts (`WorkbenchWorkspaceProviding.runAnalysis`) and used as-is for the whole run.
    func runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot) {
        _runAnalysis(selectedHits: Self.sortedSelectedHits(selectedHitsSnapshot.selectedHits))
    }

    /// Title tokens of a run, from its first hit (sorted by path) and that Sample's numeric display values.
    nonisolated static func titleTokens(hit: WorkflowMeasurementSearchHit, numericDisplay: [String: String]) -> [String: String] {
        var tokens: [String: String] = ["sample": hit.sampleBatchAndSubstrate]
        for (k, v) in numericDisplay { tokens[k] = v }
        if let testTemp = hit.conditions["temperature"], !testTemp.isEmpty { tokens["测试温度"] = testTemp }
        return tokens
    }

    nonisolated static func sortedSelectedHits(_ selectedHits: [WorkflowMeasurementSearchHit]) -> [WorkflowMeasurementSearchHit] {
        selectedHits.sorted(by: { $0.measurementFilePath < $1.measurementFilePath })
    }

    private func _runAnalysis(selectedHits: [WorkflowMeasurementSearchHit]) {
        guard !selectedHits.isEmpty else {
            analysisMessage = "Select at least one 3w measurement file."
            return
        }

        // Build title token dictionary from representative hit (stable: sorted by path)
        _titleTokens = selectedHits.first.map { Self.titleTokens(hit: $0, numericDisplay: cachedSampleNumericDisplay[$0.sampleKey] ?? [:]) } ?? [:]

        let inputFiles = Set(selectedHits.map(\.measurementFilePath))
        if !_targetInputFiles.isEmpty, inputFiles != _targetInputFiles { clearScalingTarget() }
        _targetInputFiles = inputFiles

        beginStandardRun(selectedHits)   // the RT is kept or dropped once the sweeps are in
        analysisTask?.cancel()
        scalingTask?.cancel()
        scalingTask = nil
        _analysisRevision &+= 1
        let capturedAnalysisRevision = _analysisRevision
        isAnalyzing = true
        analysisMessage = nil
        saveMessage = nil
        activePackID = nil
        isRefreshingTransportDerivedPlots = false
        transportDerivedStatus = .idle
        _clearPlots()

        // Capture global renderer settings and per-tab display state BEFORE going detached
        // so that re-analysis respects current title/axis/legend/series-label overrides.
        let capturedGlobalSettings = ThreeOmegaRendererGlobalSettings(
            workflowID: workflowID,
            showGrid: tabs.showPlotGrid,
            seriesRenderMode: tabs.seriesRenderMode,
            chartStyleOverrides: tabs.chartStyleOverrides,
            globalPlotDefaults: globalPlotDefaults,
            legendAnchor: tabs.legendAnchor,
            minGapFraction: minGapFraction,
            titleTemplate: titleTemplate,
            titleTokens: _titleTokens,
            displayUnits: displayUnitSettings.units
        )
        let capturedTabSnaps: [ThreeOmegaWorkbenchTab: WorkbenchTabDisplayStateSnapshot] =
            Dictionary(uniqueKeysWithValues: ThreeOmegaWorkbenchTab.allCases.map { ($0, tabs.displayStateSnapshot(for: $0)) })

        let capturedScaling = scalingResult
        let capturedFieldSweepSeriesOrder = fieldSweepSeriesOrder
        let capturedRTResult = cachedRTResult
        let capturedNumericDisplay: [String: [String: String]] = cachedSampleNumericDisplay
        let (capturedHarmonic, resolver) = standardIngestContext

        analysisTask = Task { [weak self] in
            guard let self else { return }
            let result = await Task.detached(priority: .userInitiated) { [selectedHits] in
                ThreeOmegaPlotComputation.ingest(
                    hits: selectedHits, rtAnalysisResult: capturedRTResult, numericDisplayBySample: capturedNumericDisplay,
                    harmonic: capturedHarmonic, resolveStandard: resolver
                )
            }.value

            guard !Task.isCancelled else { return }
            let alignedSeriesOrder = ThreeOmegaWorkspaceStore.alignSeriesOrder(old: capturedFieldSweepSeriesOrder, fieldSweeps: result.fieldSweeps)
            let snap1 = capturedTabSnaps[.fieldSweep1omega]!.with(seriesOrder: alignedSeriesOrder)
            let snap3 = capturedTabSnaps[.fieldSweep3omega]!.with(seriesOrder: alignedSeriesOrder)
            let renderSettings = capturedGlobalSettings
            let plots = await self.renderAllThreeOmegaTabs(
                ingestion: result,
                scalingResult: capturedScaling,
                globalSettings: renderSettings,
                tabSnaps: [
                    .rahe: capturedTabSnaps[.rahe]!,
                    .fieldSweep1omega: snap1,
                    .fieldSweep3omega: snap3,
                    .rahe1omegaVsDevice: capturedTabSnaps[.rahe1omegaVsDevice]!,
                    .rahe3omegaVsDevice: capturedTabSnaps[.rahe3omegaVsDevice]!,
                    .hcVsT: capturedTabSnaps[.hcVsT]!,
                    .rtCurve: capturedTabSnaps[.rtCurve]!,
                    .scaling: capturedTabSnaps[.scaling]!
                ],
                fieldSweepSeriesOrder: alignedSeriesOrder,
                analysisRevision: capturedAnalysisRevision,
                policy: .clearDisplayOverridesIfSourceChanged
            )

            // Guard against publishing stale results: if this task was cancelled while
            // rendering (a newer analysis started), discard the output without writing
            // to tabs, manifestCache, analysisMessage, or ingestionResult.
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self else { return }
                // Final cancellation check on MainActor before committing any state.
                // Prevents a race where cancel arrives between the async render completing
                // and the MainActor block being scheduled.
                guard !Task.isCancelled else { return }
                self.ingestionResult = result
                self.setFieldSweepSeriesOrder(alignedSeriesOrder)

                // Pipeline warnings (legend resolver)
                for w in plots.pipelineWarnings {
                    self.appendWarning(source: "Legend", message: w)
                }

                self.analysisMessage = IngestThreeOmegaSelectionsUseCase.runMessage(result)

                for w in result.warnings {
                    self.appendWarning(source: "Ingestion", message: w)
                }

                self._snapshotAndCacheManifestPayloads(from: selectedHits)
                self.commitRunTrace()
                self.reconcileRTAfterRun()
                self.refreshTransportDerivedPlots(reason: "analysis completed")
                self.finishStandardAnalysis(result)
                self.isAnalyzing = false
                self.refreshRelatedCharts()
                self.refreshScalingTargetOptions()
                self.prefillScalingTarget()
            }
        }
    }

    private func _clearPlots() {
        // Not tabs.clearOutputs(): that also wipes the source-identity tracker
        // preparedDisplayState (called from renderThreeOmegaTab) relies on to detect a
        // source change — wiping it here would make every full-analysis render look
        // unattributable and silently skip .clearDisplayOverridesIfSourceChanged.
        for tab in ThreeOmegaWorkbenchTab.allCases {
            tabs.clearOutputPreservingSourceIdentity(for: tab)
        }
        cachedSampleKeys = []
        cachedConditionsBySampleKey = [:]
        cachedInputFiles = []
        cachedRTFilePath = nil
    }
}
