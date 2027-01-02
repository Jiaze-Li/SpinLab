import Foundation

extension ThreeOmegaPlotRenderer {

    /// The Sample comparison (`ThreeOmegaSampleComparison`) as a plot: R_AHE across the devices and
    /// temperatures of one Sample. Nil when the chosen view has nothing comparable (the notes say why).
    func makeSampleComparisonPayload(
        result: ThreeOmegaSampleComparison.Result,
        view: ThreeOmegaSampleComparison.View,
        device: String,
        method: ThreeOmegaV3Method
    ) -> WorkbenchPlotPayload? {
        guard let harmonic = result.signalHarmonic else { return nil }
        let hLabel = "\(harmonic)ω"
        let methodTag = method == .highField ? "HFE" : "WA"
        let tabKey = harmonic == 1 ? "rahe1omegaVsDevice" : "rahe3omegaVsDevice"
        let identityTab = harmonic == 1
            ? WorkbenchPlotSeriesIdentityTabKey.threeOmegaRAHE1omegaVsDevice
            : WorkbenchPlotSeriesIdentityTabKey.threeOmegaRAHE3omegaVsDevice
        let yQuantity: WorkbenchPhysicalQuantity = harmonic == 1 ? .rahe1omega : .rahe3omega
        let xQuantity: WorkbenchPhysicalQuantity = view == .byTemperature ? .deviceAngle : .temperature
        let xUnit = displayUnits[xQuantity]
        let yUnit = displayUnits[yQuantity]
        let isAngleView = view == .byTemperature
        let isSingleGroup = isAngleView && result.comparableGroups.count == 1

        func series(label: String, id: String, points: [ThreeOmegaSampleComparison.Point], x: (ThreeOmegaSampleComparison.Point) -> Double, tag: (ThreeOmegaSampleComparison.Point) -> String) -> WorkbenchPlotSeries {
            WorkbenchPlotSeries(
                label: label,
                x: WorkbenchDisplayUnitSettings.convert(points.map(x), for: xQuantity, to: xUnit),
                y: WorkbenchDisplayUnitSettings.convert(points.map(\.value), for: yQuantity, to: yUnit),
                renderMode: .scatter,
                renderModeLocked: true,
                pointLabels: points.map(tag),
                metadata: _seriesMetadata(tabKey: identityTab, seriesRole: "series", stableSemanticID: id),
                colorHex: isSingleGroup ? "#000000" : nil,
                hollowMarkers: isAngleView
            )
        }

        // The old single-temperature plot had one series with this id; a Plot saved from it keeps its
        // hidden/renamed/styled state when that one series is what the comparison draws.
        let legacyID: String? = view == .byTemperature && result.comparableGroups.count == 1
            ? (harmonic == 1 ? "rahe-1omega" : "rahe-3omega") : nil
        let plotSeries: [WorkbenchPlotSeries]
        switch view {
        case .byTemperature:
            plotSeries = result.comparableGroups.enumerated().map { index, group in
                let points = group.points.filter { $0.angle != nil }.sorted { ($0.angle ?? 0) < ($1.angle ?? 0) }
                let freqSuffix = result.hasMultipleFrequencies
                    ? group.frequencyHz.map { String(format: "-F%.4g", $0) } ?? "-Funknown"
                    : ""
                return series(
                    label: ThreeOmegaSampleComparison.conditionText(group, result),
                    id: legacyID ?? String(format: "cmp-byT-%d-T%.4f-I%.6g%@", index, group.temperatureK, group.currentA, freqSuffix),
                    points: points
                ) { $0.angle ?? 0 } tag: { String(format: "%g°", $0.angle ?? 0) }
            }
        case .byDevice:
            plotSeries = result.deviceSeries.enumerated().map { index, item in
                let freqSuffix = result.hasMultipleFrequencies
                    ? item.frequencyHz.map { String(format: "-F%.4g", $0) } ?? "-Funknown"
                    : ""
                return series(
                    label: ThreeOmegaSampleComparison.seriesText(item, result),
                    id: "cmp-byD-\(index)-\(item.device)-I\(String(format: "%.6g", item.currentA))\(freqSuffix)",
                    points: item.points
                ) { $0.temperatureK } tag: { String(format: "%g K", ($0.temperatureK * 10).rounded() / 10) }
            }
        }
        guard !plotSeries.isEmpty else { return nil }

        var styleParams: [String: String] = [:]
        if isAngleView {
            styleParams["xTickStep"] = "90"
            styleParams["showZeroYLine"] = "true"
            let distinctAngles = Set(
                result.comparableGroups
                    .flatMap(\.points)
                    .compactMap(\.angle)
                    .map { Int($0.rounded()) }
            )
            if distinctAngles.count >= 3 {
                styleParams["polarCompanion"] = "true"
            }
        }

        return WorkbenchPlotPayload(
            workflowID: workflowID,
            workflowDisplayName: "3w",
            title: _defaultTitle("R_AHE(\(hLabel)) (\(methodTag))", device: device, deviceMode: _deviceMode(for: device)),
            axisMapping: WorkbenchAxisMapping(
                xField: WorkbenchPlotDisplayVocabulary.plotLabel(for: xQuantity, displayUnit: xUnit),
                yField: WorkbenchPlotDisplayVocabulary.plotLabel(for: yQuantity, displayUnit: yUnit, signalHarmonic: harmonic)
            ),
            series: plotSeries,
            semanticParams: [
                "device": device, "tabKey": tabKey, "harmonic": hLabel, "v3method": methodTag, "comparison": view.rawValue,
                // A series covers many sweeps, so the files that put a point on the plot are recorded here.
                "sourceFiles": result.plottedSourceRefs(view: view).sorted().joined(separator: "\n"),
            ],
            styleParams: styleParams
        )
    }
}
