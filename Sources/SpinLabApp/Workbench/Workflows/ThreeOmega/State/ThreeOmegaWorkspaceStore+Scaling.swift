import Foundation

@MainActor
extension ThreeOmegaWorkspaceStore {

    /// Internal compatibility entrypoint for the old manual workflow.
    /// The view no longer exposes Run Scaling as a required action.
    func runScaling() {
        refreshTransportDerivedPlots(reason: "manual")
    }

    /// Recomputes the transport-derived Scaling Law tab from the current cached analysis state.
    /// Missing RT/geometry is surfaced locally via `transportDerivedStatus` instead of the global
    /// analysis message.
    func refreshTransportDerivedPlots(reason: String) {
        _ = reason
        scalingTask?.cancel()
        scalingTask = nil
        // A Scaling redraw still in flight belongs to the previous inputs.
        _scalingRenderRevision &+= 1

        guard let result = ingestionResult else {
            isRefreshingTransportDerivedPlots = false
            transportDerivedStatus = .idle
            scalingResult = nil
            _clearScalingTabOutput()
            _clearTemperatureDependenceTabOutput()
            return
        }

        let currentRT = result.rtResult
        // A run on standard Datasets takes the device's dimensions from the Sample and says what is missing.
        let plan = standardPlan
        if let plan {
            if let dims = plan.dimensions { geometry = plan.geometry; _ = dims }
            guard plan.isReady, let rt = currentRT else {
                isRefreshingTransportDerivedPlots = false
                transportDerivedStatus = .unavailable("Scaling Law unavailable: " + plan.blockers.joined(separator: "; ") + ".")
                scalingResult = nil
                candidateEpoch &+= 1
                _clearScalingTabOutput()
                _clearTemperatureDependenceTabOutput()
                return
            }
            _ = rt
        }
        let missingRequirements = plan == nil ? _missingTransportRequirements(rtResult: currentRT) : []
        guard missingRequirements.isEmpty, let rt = currentRT else {
            isRefreshingTransportDerivedPlots = false
            transportDerivedStatus = .missing(missingRequirements)
            scalingResult = nil
            _clearScalingTabOutput()
            _clearTemperatureDependenceTabOutput()
            return
        }

        let capturedResult = result
        let capturedGeometry = plan?.geometry ?? geometry
        let capturedSweeps = plan?.sweeps ?? result.fieldSweeps
        let capturedPlan = plan
        let capturedRanges = fitRanges
        let capturedV3Method = v3Method
        let capturedAnalysisRevision = _analysisRevision

        _renderRevision &+= 1
        isRefreshingTransportDerivedPlots = true
        transportDerivedStatus = .refreshing

        scalingTask = Task { [weak self] in
            guard let self else { return }
            let scalingRes = await Task.detached(priority: .userInitiated) {
                let scalingUseCase = ThreeOmegaScalingUseCase()
                var computed = scalingUseCase.executeWithIRms(
                    fieldSweeps: capturedSweeps,
                    rtResult: rt,
                    geometry: capturedGeometry,
                    fitRanges: capturedRanges,
                    v3Method: capturedV3Method
                )
                computed.rtSourceFilePath = rt.sourceFilePath
                computed.rtChannelID = rt.channelID
                computed.device = capturedPlan?.device
                computed.dimensions = capturedPlan?.dimensions
                computed.rtDevice = capturedPlan == nil ? nil : rt.device
                return computed
            }.value

            // Display state is read at draw time. A redraw arriving during the first draw earns one
            // more, which is published regardless: redraws that never pause (a dragged control)
            // must not hold back the result.
            guard !Task.isCancelled else { return }
            func draw(revision: UInt64?) async -> ThreeOmegaTabRenderResult {
                await self.renderThreeOmegaTab(
                    .scaling,
                    ingestion: capturedResult,
                    scalingResult: scalingRes,
                    fieldSweepSeriesOrder: nil,
                    globalSettings: self._scalingRendererSettings(),
                    tabSnapshot: self.tabs.displayStateSnapshot(for: .scaling),
                    revision: revision,
                    analysisRevision: capturedAnalysisRevision,
                    policy: .preserveDisplayOverrides
                )
            }
            var drawnRevision = self._scalingRenderRevision
            var scalingRenderResult = await draw(revision: drawnRevision)
            if !Task.isCancelled, drawnRevision != self._scalingRenderRevision {
                drawnRevision = self._scalingRenderRevision
                scalingRenderResult = await draw(revision: nil)
            }
            guard !Task.isCancelled else { return }

            self.scalingResult = scalingRes
            self.scalingRunToken &+= 1
            self.candidateEpoch &+= 1
            self._refreshManifestPayloads()

            if scalingRes.points.count >= 2 {
                if scalingRenderResult.imageData != nil {
                    self.transportDerivedStatus = .ready
                } else {
                    self.transportDerivedStatus = .unavailable("Scaling Law render failed.")
                }
            } else {
                self.transportDerivedStatus = .unavailable("Scaling Law unavailable: fewer than 2 valid points.")
            }

            self.isRefreshingTransportDerivedPlots = false
            // A redraw that arrived during the published draw is now an ordinary one.
            if drawnRevision != self._scalingRenderRevision {
                self._rerender(tab: .scaling)
            }

            for warning in scalingRenderResult.warnings + scalingRes.warnings {
                self.appendWarning(source: "Scaling", message: warning)
                print("[SpinLab][3ω Scaling] \(warning)")
            }

            // Temperature Dependence is a separate DualAxis render path. Keep it out of the
            // Cartesian XY scaling render and re-render it from the committed scaling result plus
            // the DualAxis display-state snapshot.
            self.rerenderTemperatureDependenceForDualAxisControlChange()
        }
    }

    private func _scalingRendererSettings() -> ThreeOmegaRendererGlobalSettings {
        ThreeOmegaRendererGlobalSettings(
            workflowID: workflowID,
            showGrid: tabs.showPlotGrid,
            seriesRenderMode: tabs.seriesRenderMode,
            chartStyleOverrides: tabs.chartStyleOverrides,
            globalPlotDefaults: globalPlotDefaults,
            legendAnchor: tabs.legendAnchor,
            minGapFraction: minGapFraction,
            titleTemplate: titleTemplate,
            titleTokens: _titleTokens
        )
    }

    private func _clearScalingTabOutput() {
        tabs.setOutput(
            TabRenderOutput(imageData: nil, layout: nil, manifestPayload: nil, displayPayload: nil),
            for: .scaling
        )
    }

    private func _clearTemperatureDependenceTabOutput() {
        // Invalidate any in-flight Temperature Dependence render so it cannot repopulate a cleared tab.
        _temperatureDependenceRevision &+= 1
        tabs.setOutput(
            TabRenderOutput(
                imageData: nil,
                renderKind: .dualAxis,
                layout: nil,
                manifestPayload: nil,
                displayPayload: nil,
                dualAxisLayout: nil,
                dualAxisPayload: nil
            ),
            for: .temperatureDependence
        )
    }

    private func _missingTransportRequirements(rtResult: ThreeOmegaRTResult?) -> [ThreeOmegaTransportRequirement] {
        var requirements: [ThreeOmegaTransportRequirement] = []
        if let rtResult {
            if rtResult.temperatureK.isEmpty || rtResult.rxx.isEmpty || rtResult.temperatureK.count != rtResult.rxx.count {
                requirements.append(.rt)
            }
        } else {
            requirements.append(.rt)
        }
        if geometry.lxx <= 0 { requirements.append(.lxx) }
        if geometry.lxy <= 0 { requirements.append(.lxy) }
        if geometry.dNm <= 0 { requirements.append(.d) }
        return requirements
    }
}
