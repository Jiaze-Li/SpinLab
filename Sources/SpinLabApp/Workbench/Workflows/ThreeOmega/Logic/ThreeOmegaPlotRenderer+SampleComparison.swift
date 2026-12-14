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
        let harmonic = result.quantity.harmonic
        let hLabel = harmonic == 1 ? "1ω" : "3ω"
        let methodTag = method == .highField ? "HFE" : "WA"
        let tabKey = harmonic == 1 ? "rahe1omegaVsDevice" : "rahe3omegaVsDevice"
        let identityTab = harmonic == 1
            ? WorkbenchPlotSeriesIdentityTabKey.threeOmegaRAHE1omegaVsDevice
            : WorkbenchPlotSeriesIdentityTabKey.threeOmegaRAHE3omegaVsDevice
        let yQuantity: WorkbenchPhysicalQuantity = harmonic == 1 ? .rahe1omega : .rahe3omega
        let xQuantity: WorkbenchPhysicalQuantity = view == .byTemperature ? .deviceAngle : .temperature
        let xUnit = displayUnits[xQuantity]
        let yUnit = displayUnits[yQuantity]

        func series(label: String, id: String, points: [ThreeOmegaSampleComparison.Point], x: (ThreeOmegaSampleComparison.Point) -> Double, tag: (ThreeOmegaSampleComparison.Point) -> String) -> WorkbenchPlotSeries {
            WorkbenchPlotSeries(
                label: label,
                x: WorkbenchDisplayUnitSettings.convert(points.map(x), for: xQuantity, to: xUnit),
                y: WorkbenchDisplayUnitSettings.convert(points.map(\.value), for: yQuantity, to: yUnit),
                renderMode: .scatter,
                renderModeLocked: true,
                pointLabels: points.map(tag),
                metadata: _seriesMetadata(tabKey: identityTab, seriesRole: "series", stableSemanticID: id)
            )
        }

        var plotSeries: [WorkbenchPlotSeries] = []
        switch view {
        case .byTemperature:
            plotSeries = result.comparableGroups.enumerated().map { index, group in
                let points = group.points.filter { $0.angle != nil }.sorted { ($0.angle ?? 0) < ($1.angle ?? 0) }
                return series(
                    label: ThreeOmegaSampleComparison.conditionText(group, result),
                    id: String(format: "cmp-byT-%d-T%.4f-I%.6g", index, group.temperatureK, group.currentA),
                    points: points
                ) { $0.angle ?? 0 } tag: { String(format: "%g°", $0.angle ?? 0) }
            }
        case .byDevice:
            plotSeries = result.deviceSeries.enumerated().map { index, item in
                series(
                    label: ThreeOmegaSampleComparison.seriesText(item, result),
                    id: "cmp-byD-\(index)-\(item.device)-I\(String(format: "%.6g", item.currentA))",
                    points: item.points
                ) { $0.temperatureK } tag: { String(format: "%g K", ($0.temperatureK * 10).rounded() / 10) }
            }
        }
        guard !plotSeries.isEmpty else { return nil }

        // The old single-temperature plot had one series with this id; a Plot saved from it keeps its
        // hidden/renamed/styled state when that one series is what the comparison draws.
        if view == .byTemperature, plotSeries.count == 1 {
            plotSeries[0].metadata = _seriesMetadata(
                tabKey: identityTab, seriesRole: "series", stableSemanticID: harmonic == 1 ? "rahe-1omega" : "rahe-3omega"
            )
        }

        return WorkbenchPlotPayload(
            workflowID: workflowID,
            workflowDisplayName: "3w",
            title: _defaultTitle("R_AHE(\(hLabel)) (\(methodTag))", device: device, deviceMode: _deviceMode(for: device)),
            axisMapping: WorkbenchAxisMapping(
                xField: WorkbenchPlotDisplayVocabulary.plotLabel(for: xQuantity, displayUnit: xUnit),
                yField: WorkbenchPlotDisplayVocabulary.plotLabel(for: yQuantity, displayUnit: yUnit)
            ),
            series: plotSeries,
            semanticParams: [
                "device": device, "tabKey": tabKey, "v3method": methodTag, "comparison": view.rawValue,
                // A series covers many sweeps, so the files that put a point on the plot are recorded here.
                "sourceFiles": result.plottedSourceRefs(view: view).sorted().joined(separator: "\n"),
            ]
        )
    }
}
