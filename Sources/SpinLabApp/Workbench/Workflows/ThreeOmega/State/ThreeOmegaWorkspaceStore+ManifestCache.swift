import Foundation
import SpinLabDomain

/// Builds and caches the 3ω manifest payloads from the analysis results.
@MainActor
extension ThreeOmegaWorkspaceStore {
    // MARK: - Manifest payload helpers

    private func _buildManifestPayload(
        tab: ThreeOmegaWorkbenchTab,
        device: String,
        deviceMode: String,
        devices: [String],
        inputFiles: [String],
        fieldSweeps: [ThreeOmegaFieldSweepResult],
        seriesOrder: [String]? = nil,
        rtFilePath: String?,
        titleTemplate: String,
        titleTokens: [String: String],
        v3Method: ThreeOmegaV3Method
    ) -> WorkbenchPlotPayload? {
        let methodTag = v3Method == .highField ? "HFE" : "WA"
        let isAngleSweep = deviceMode == "angleSweep"
        let deviceToken = isAngleSweep ? "" : device
        let devicesToken = devices.isEmpty ? "" : devices.joined(separator: ",")

        func resolveTitle(_ tabName: String) -> String {
            ThreeOmegaFormalFigure.manifestTitle(tabName, device: device, deviceMode: deviceMode, titleTemplate: titleTemplate, titleTokens: titleTokens)
        }

        func makePayload(title: String, xField: String, yField: String, files: [String], tabKey: String, extraParams: [String: String] = [:]) -> WorkbenchPlotPayload {
            var params: [String: String] = ["tabKey": tab.stableKey]
            if !deviceToken.isEmpty {
                params["device"] = deviceToken
            }
            if isAngleSweep {
                params["deviceMode"] = "angleSweep"
                if !devicesToken.isEmpty {
                    params["devices"] = devicesToken
                }
            }
            for (k, v) in extraParams { params[k] = v }
            return WorkbenchPlotPayload(
                workflowID: workflowID,
                workflowDisplayName: "3w",
                title: title,
                axisMapping: WorkbenchAxisMapping(xField: xField, yField: yField),
                series: files.map { sourceRef in
                    WorkbenchPlotSeries(
                        label: URL(fileURLWithPath: sourceRef).lastPathComponent,
                        x: [],
                        y: [],
                        sourceRef: sourceRef,
                        metadata: WorkbenchSeriesIdentityMetadata.metadata(
                            seriesIdentityKey: WorkbenchSeriesIdentityMetadata.seriesIdentityKey(
                                workflowID: workflowID,
                                tabKey: tabKey,
                                seriesRole: "series",
                                stableSemanticID: sourceRef
                            )
                        )
                    )
                },
                semanticParams: params
            )
        }

        switch tab {
        case .rahe:
            guard let ingestion = ingestionResult else { return nil }
            var renderer = ThreeOmegaPlotRenderer()
            renderer.titleTemplate = titleTemplate
            renderer.titleTokens = titleTokens
            renderer.minGapFraction = minGapFraction
            return ThreeOmegaPlotComputation.manifestPayload(
                .rahe, ingestion: ingestion, seriesOrder: seriesOrder, methods: computationMethods, renderer: renderer
            )
        case .rahe1omegaVsT, .rahe3omegaVsT:
            return nil
        case .fieldSweep1omega, .fieldSweep3omega, .rahe1omegaVsDevice, .rahe3omegaVsDevice:
            guard let ingestion = ingestionResult else { return nil }
            return ThreeOmegaFormalFigure.savedManifestPayload(
                tab, ingestion: ingestion, workflowID: workflowID, inputFiles: inputFiles, seriesOrder: seriesOrder,
                titleTemplate: titleTemplate, titleTokens: titleTokens, displayUnits: displayUnitSettings.units, methods: computationMethods
            )
        case .hcVsT:
            let hcUnit = WorkbenchMagneticFieldDisplayPolicy.preferredUnit(
                values: fieldSweeps.compactMap(\.hc1omega) + fieldSweeps.compactMap(\.hc3omega), sourceUnit: .tesla
            )
            return makePayload(
                title: resolveTitle("Hc"),
                xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .temperature),
                yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .coerciveField, unit: hcUnit),
                files: _contributingFiles(inputFiles, sweeps: fieldSweeps) { $0.hc1omega != nil || $0.hc3omega != nil },
                tabKey: WorkbenchPlotSeriesIdentityTabKey.threeOmegaHcVsT
            )
        case .rtCurve:
            guard let rtPath = ingestionResult?.rtResult?.sourceFilePath ?? rtFilePath else { return nil }
            return makePayload(
                title: resolveTitle("RT"),
                xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .temperature),
                yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .rxx),
                files: [rtPath],
                tabKey: WorkbenchPlotSeriesIdentityTabKey.threeOmegaRT
            )
        case .scaling:
            let rangeSig = fitRanges
                .sorted { ($0.tLo ?? 0) < ($1.tLo ?? 0) }
                .map { "\($0.tLo ?? 0)K-\($0.tHi ?? 9999)K" }
                .joined(separator: ",")
            var files = inputFiles
            var params = ["v3method": methodTag, "fitRanges": rangeSig]
            if let scalingResult {
                // From the points themselves; a result without recorded sources keeps every input.
                let used = scalingResult.points.compactMap(\.sourceFilePath)
                if used.count == scalingResult.points.count {
                    files = inputFiles.filter(Set(used).contains)
                }
                if let rt = scalingResult.rtSourceFilePath {
                    files.append(rt)
                    params["rtSourceFile"] = rt
                    if let channel = scalingResult.rtChannelID { params["rtChannel"] = channel }
                }
            }
            return makePayload(
                title: resolveTitle("Scaling Law") + " (\(methodTag))",
                xField: WorkbenchPlotDisplayVocabulary.plotLabel(for: .scalingLawX, displayUnit: displayUnitSettings.unit(for: .scalingLawX)),
                yField: WorkbenchPlotDisplayVocabulary.plotLabel(for: .scalingLawY, displayUnit: displayUnitSettings.unit(for: .scalingLawY)),
                files: files,
                tabKey: WorkbenchPlotSeriesIdentityTabKey.threeOmegaScaling,
                extraParams: params
            )
        case .temperatureDependence:
            return nil
        }
    }

    /// Caches manifest payloads for all tabs after analysis completes.
    /// Snapshots sampleKeys, conditions, inputFiles from the current selection.
    /// Called once after runAnalysis completes; scaling re-runs call `_refreshManifestPayloads()` instead.
    ///
    /// Pack restore path calls the no-arg overload (reads cachedSearchResults after it has been
    /// written from the pack). Analysis path calls the parameterized overload with the run-scoped
    /// selectedHits captured at runAnalysis entry, so stale cachedSearchResults cannot corrupt
    /// cachedInputFiles for a snapshot-driven run.
    func _snapshotAndCacheManifestPayloads(from selectedHits: [WorkflowMeasurementSearchHit]) {
        // Only selections the analysis actually used: a rejected file is neither an input nor an owner.
        let sweeps = ingestionResult?.fieldSweeps ?? []
        let parsedPaths = Set(sweeps.compactMap(\.sourceFilePath))
        let usedHits = selectedHits.filter { parsedPaths.contains($0.measurementFilePath) }
        let selectedHits = usedHits.isEmpty || sweeps.contains { $0.sourceFilePath == nil } ? selectedHits : usedHits

        // Snapshot from current selection — frozen for the lifetime of this analysis run
        cachedInputFiles = selectedHits.map { $0.measurementFilePath }
        cachedRTFilePath = selectedRTHit?.measurementFilePath
        var seen = Set<String>()
        cachedSampleKeys = selectedHits.compactMap { seen.insert($0.sampleKey).inserted ? $0.sampleKey : nil }
        var condMap: [String: [String: String]] = [:]
        for hit in selectedHits where condMap[hit.sampleKey] == nil {
            condMap[hit.sampleKey] = hit.conditions
        }
        cachedConditionsBySampleKey = condMap

        _refreshManifestPayloads()
    }

    /// Legacy/restore overload: derives selectedHits from cachedSearchResults.
    /// Used by restoreFromPack(), which writes cachedSearchResults before calling this.
    func _snapshotAndCacheManifestPayloads() {
        let ids = selectionReading?.selectedIDs(for: workflowID) ?? []
        let selectedHits = cachedSearchResults
            .filter { ids.contains($0.id) }
            .sorted(by: { $0.measurementFilePath < $1.measurementFilePath })
        _snapshotAndCacheManifestPayloads(from: selectedHits)
    }

    /// Planner-backed compatibility helper for tests and older manifest-cache characterization.
    /// Preserves canonical visual order without hidden filtering or stack placement.
    nonisolated static func manifestOrderedFieldSweeps(
        _ fieldSweeps: [ThreeOmegaFieldSweepResult],
        seriesOrder: [String]?
    ) -> [ThreeOmegaFieldSweepResult] {
        let rawSeries = fieldSweeps.map { sweep in
            WorkbenchPlotSeries(
                label: "",
                x: [],
                y: [],
                sourceRef: sweep.sourceFilePath,
                sampleID: sweep.sampleID
            )
        }
        let plan = SeriesVisualPlanner.plan(
            SeriesVisualPlanningInput(
                series: rawSeries,
                visualSeriesOrder: seriesOrder,
                hiddenSeriesKeys: [],
                stackingPolicy: .none
            )
        )
        let keyedSweeps = Dictionary(uniqueKeysWithValues: zip(
            WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: rawSeries).map(\.identityKey),
            fieldSweeps
        ))
        return WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: plan.visualSeries).compactMap { keyedSweeps[$0.identityKey] }
    }


    /// Rebuilds manifest payloads from cached (frozen) inputFiles/sampleKeys.
    /// Safe to call after scaling reruns — does NOT re-read UI selection.
    func _refreshManifestPayloads(only: ThreeOmegaWorkbenchTab? = nil) {
        print("[PERF][manifest] refresh workspace=ThreeOmega")
        let device = ingestionResult?.device ?? ""
        let deviceMode = ingestionResult?.deviceMode ?? "single"
        let devices = ingestionResult?.devices ?? []
        let fieldSweeps = ingestionResult?.fieldSweeps ?? []
        let sharedFieldSweepSeriesOrder = fieldSweepSeriesOrder
            ?? Self.defaultFieldSweepVisualSeriesOrder(
                from: fieldSweeps,
                workflowID: workflowID,
                tab: .fieldSweep1omega
            )

        // The RT actually held by this analysis, not whatever is selected now.
        if let path = ingestionResult?.rtResult?.sourceFilePath {
            cachedRTFilePath = path
        }

        for tab in ThreeOmegaWorkbenchTab.visibleTabs where only == nil || tab == only {
            if tab == .temperatureDependence {
                continue
            }
            let seriesOrder: [String]?
            switch tab {
            case .fieldSweep1omega, .fieldSweep3omega:
                seriesOrder = sharedFieldSweepSeriesOrder
            default:
                seriesOrder = tabs.state(for: tab).seriesOrder
            }
            let rawPayload = _buildManifestPayload(
                tab: tab,
                device: device,
                deviceMode: deviceMode,
                devices: devices,
                inputFiles: cachedInputFiles,
                fieldSweeps: fieldSweeps,
                seriesOrder: seriesOrder,
                rtFilePath: cachedRTFilePath,
                titleTemplate: titleTemplate,
                titleTokens: _titleTokens,
                v3Method: v3Method
            )
            if let rawPayload, rawPayload.seriesReorderable {
                let identities = WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: rawPayload.series)
                if Set(identities.map(\.identityKey)).count != identities.count {
                    let message = "Reorderable \(tab.stableKey) manifest payload has duplicate series identity keys."
                    assertionFailure(message)
                    appendWarning(source: "Manifest", message: message)
                }
            }
            var existing = tabs.tabOutputs[tab] ?? TabRenderOutput()
            existing.manifestPayload = rawPayload
            tabs.setOutput(existing, for: tab)
        }
    }


    /// The input files whose sweep put a point on the plot. Legacy sweeps without a recorded
    /// source cannot be matched, so the inputs are then left as they are.
    private func _contributingFiles(
        _ inputFiles: [String],
        sweeps: [ThreeOmegaFieldSweepResult],
        where contributes: (ThreeOmegaFieldSweepResult) -> Bool
    ) -> [String] {
        guard !sweeps.contains(where: { $0.sourceFilePath == nil }) else { return inputFiles }
        let used = Set(sweeps.filter(contributes).compactMap(\.sourceFilePath))
        return inputFiles.filter(used.contains)
    }

    /// Sample that owns a sweep (`sampleID` is "<sampleKey>#<temperature>").
    nonisolated static func owningSampleKey(of sweep: ThreeOmegaFieldSweepResult) -> String? {
        guard let id = sweep.sampleID, let separator = id.lastIndex(of: "#") else { return nil }
        return String(id[..<separator])
    }
}
