import Foundation
import SpinLabDomain

@MainActor
extension ThreeOmegaWorkspaceStore {

    // MARK: - Manifest payload helpers

    /// Builds a manifest payload for the given tab with sourceRef properly filled.
    private func _projectFieldSweepSeries(
        sweeps: [ThreeOmegaFieldSweepResult],
        inputFiles: [String],
        yValues: KeyPath<ThreeOmegaFieldSweepResult, [Double]>,
        tabKey: String,
        fieldUnit: MagneticFieldUnit
    ) -> [WorkbenchPlotSeries] {
        sweeps.enumerated().map { index, sweep in
            let sourceRef = sweep.sourceFilePath ?? (index < inputFiles.count ? inputFiles[index] : nil)
            let stableSemanticID = WorkbenchSeriesIdentityMetadata.stableSemanticID(
                sourceRef: sourceRef,
                sampleID: sweep.sampleID,
                fallback: sourceRef
            ) ?? ""
            return WorkbenchPlotSeries(
                label: _temperatureLabel(sweep.temperatureK),
                x: sweep.hField.map { UnitBook.convert($0, fromSymbol: MagneticFieldUnit.tesla.symbol, toSymbol: fieldUnit.symbol) },
                y: sweep[keyPath: yValues],
                sourceRef: sourceRef,
                sampleID: sweep.sampleID,
                metadata: WorkbenchSeriesIdentityMetadata.metadata(
                    base: sweep.sampleMetadata ?? [:],
                    seriesIdentityKey: WorkbenchSeriesIdentityMetadata.seriesIdentityKey(
                        workflowID: workflowID,
                        tabKey: tabKey,
                        seriesRole: "sweep",
                        stableSemanticID: stableSemanticID
                    )
                )
            )
        }
    }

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
            var tokens = titleTokens
            tokens["tab"] = tabName
            if isAngleSweep {
                tokens["device"] = ""
                tokens["deviceMode"] = "angleSweep"
            } else {
                tokens["device"] = device
            }
            var result = titleTemplate
            for (key, value) in tokens {
                result = result.replacingOccurrences(of: "#\(key)", with: value)
            }
            result = result.replacingOccurrences(of: "#\\S+", with: "", options: .regularExpression)
            return result.split(separator: " ").joined(separator: " ").trimmingCharacters(in: .whitespaces)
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
            var renderer = ThreeOmegaPlotRenderer()
            renderer.titleTemplate = titleTemplate
            renderer.titleTokens = titleTokens
            renderer.minGapFraction = minGapFraction
            return renderer.makeRAHEPayload(
                sweeps: fieldSweeps,
                device: device,
                seriesOrder: seriesOrder,
                rahe1Method: rahe1omegaMethod,
                rahe3Method: rahe3omegaMethod
            )
        case .rahe1omegaVsT, .rahe3omegaVsT:
            return nil
        case .fieldSweep1omega:
            let fieldUnit = WorkbenchMagneticFieldDisplayPolicy.preferredUnit(
                values: fieldSweeps.flatMap(\.hField), sourceUnit: .tesla
            )
            var payload = WorkbenchPlotPayload(
                workflowID: workflowID,
                workflowDisplayName: "3w",
                title: resolveTitle("R(1ω)"),
                axisMapping: WorkbenchAxisMapping(
                    xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .externalMagneticField, unit: fieldUnit),
                    yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .resistance1omega)
                ),
                series: _plannedFieldSweepManifestSeries(
                    sweeps: fieldSweeps,
                    inputFiles: inputFiles,
                    seriesOrder: seriesOrder,
                    yValues: \.r1omega,
                    tabKey: WorkbenchPlotSeriesIdentityTabKey.threeOmegaR1omegaVsH
                ),
                semanticParams: Self.fieldSweepSemanticParams(
                    tab: tab,
                    device: device,
                    deviceMode: deviceMode,
                    devices: devices
                ),
                seriesReorderable: true
            )
            _ = WorkbenchRenderPipeline.applyLegendDimensionResolution(to: &payload)
            return payload
        case .fieldSweep3omega:
            let fieldUnit = WorkbenchMagneticFieldDisplayPolicy.preferredUnit(
                values: fieldSweeps.flatMap(\.hField), sourceUnit: .tesla
            )
            var payload = WorkbenchPlotPayload(
                workflowID: workflowID,
                workflowDisplayName: "3w",
                title: resolveTitle("R(3ω)"),
                axisMapping: WorkbenchAxisMapping(
                    xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .externalMagneticField, unit: fieldUnit),
                    yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .resistance3omega)
                ),
                series: _plannedFieldSweepManifestSeries(
                    sweeps: fieldSweeps,
                    inputFiles: inputFiles,
                    seriesOrder: seriesOrder,
                    yValues: \.r3omega,
                    tabKey: WorkbenchPlotSeriesIdentityTabKey.threeOmegaR3omegaVsH
                ),
                semanticParams: Self.fieldSweepSemanticParams(
                    tab: tab,
                    device: device,
                    deviceMode: deviceMode,
                    devices: devices
                ),
                seriesReorderable: true
            )
            _ = WorkbenchRenderPipeline.applyLegendDimensionResolution(to: &payload)
            return payload
        case .rahe1omegaVsDevice:
            let tag = rahe1omegaVsDeviceMethod == .highField ? "HFE" : "WA"
            return makePayload(
                title: resolveTitle("RAHE(1ω)") + " (\(tag))",
                xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: comparisonView == .byDevice ? .temperature : .deviceAngle),
                yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .rahe1omega),
                files: _contributingFiles(inputFiles, sweeps: fieldSweeps) { [plotted = ThreeOmegaSampleComparison.compute(
                    sweeps: fieldSweeps, quantity: .rahe1omega, method: rahe1omegaVsDeviceMethod
                ).plottedSourceRefs(view: comparisonView)] in
                    plotted.contains($0.stableSourceRef)
                },
                tabKey: WorkbenchPlotSeriesIdentityTabKey.threeOmegaRAHE1omegaVsDevice,
                extraParams: ["v3method": tag]
            )
        case .rahe3omegaVsDevice:
            let tag = rahe3omegaVsDeviceMethod == .highField ? "HFE" : "WA"
            return makePayload(
                title: resolveTitle("RAHE(3ω)") + " (\(tag))",
                xField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: comparisonView == .byDevice ? .temperature : .deviceAngle),
                yField: WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .rahe3omega),
                files: _contributingFiles(inputFiles, sweeps: fieldSweeps) { [plotted = ThreeOmegaSampleComparison.compute(
                    sweeps: fieldSweeps, quantity: .rahe3omega, method: rahe3omegaVsDeviceMethod
                ).plottedSourceRefs(view: comparisonView)] in
                    plotted.contains($0.stableSourceRef)
                },
                tabKey: WorkbenchPlotSeriesIdentityTabKey.threeOmegaRAHE3omegaVsDevice,
                extraParams: ["v3method": tag]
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

    /// Builds field-sweep manifest series using the canonical visual order contract.
    /// Hidden filtering and stack placement stay out of the manifest cache path.
    private func _plannedFieldSweepManifestSeries(
        sweeps: [ThreeOmegaFieldSweepResult],
        inputFiles: [String],
        seriesOrder: [String]?,
        yValues: KeyPath<ThreeOmegaFieldSweepResult, [Double]>,
        tabKey: String
    ) -> [WorkbenchPlotSeries] {
        let fieldUnit = WorkbenchMagneticFieldDisplayPolicy.preferredUnit(
            values: sweeps.flatMap(\.hField), sourceUnit: .tesla
        )
        let rawSeries = _projectFieldSweepSeries(
            sweeps: sweeps,
            inputFiles: inputFiles,
            yValues: yValues,
            tabKey: tabKey,
            fieldUnit: fieldUnit
        )
        let plan = SeriesVisualPlanner.plan(
            SeriesVisualPlanningInput(
                series: rawSeries,
                visualSeriesOrder: seriesOrder,
                hiddenSeriesKeys: [],
                stackingPolicy: .none
            )
        )
        return plan.visualSeries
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

    private func _temperatureLabel(_ temperatureK: Double) -> String {
        "\(Int(temperatureK.rounded())) K"
    }

    /// Single source of truth for field-sweep manifest `semanticParams`, shared by
    /// `_buildManifestPayload` and `renderThreeOmegaTab` so rerenders never drop `tabKey` or `device`.
    nonisolated static func fieldSweepSemanticParams(
        tab: ThreeOmegaWorkbenchTab,
        device: String,
        deviceMode: String,
        devices: [String]
    ) -> [String: String] {
        if deviceMode == "angleSweep" {
            let devicesToken = devices.isEmpty ? "" : devices.joined(separator: ",")
            return ["tabKey": tab.stableKey, "deviceMode": "angleSweep", "devices": devicesToken]
        }
        return ["device": device, "tabKey": tab.stableKey]
    }
}
