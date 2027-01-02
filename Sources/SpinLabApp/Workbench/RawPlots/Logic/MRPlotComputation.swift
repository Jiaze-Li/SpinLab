import Foundation
import SpinLabDomain

/// Page-independent MR (%) calculation and temperature-stacked plot builder reusing `RawPlotLoop.mrPercent`.
enum MRPlotComputation {

    struct MRSweep: Sendable, Hashable {
        var temperatureK: Double
        var fieldT: [Double]
        var resistanceOhm: [Double]
        var device: String
        var label: String? = nil
    }

    struct Settings: Sendable, Equatable {
        /// Net gap between stacked curves = max peak-to-peak × gap; 0 = not stacked.
        var minGapFraction: Double = 0.3
        var device: String = ""
        var sampleName: String = ""
        var displayUnits: [WorkbenchPhysicalQuantity: String] = [:]
    }

    struct PlotData: Sendable {
        let displayPayload: WorkbenchPlotPayload
        let baseOptions: WorkbenchChartRenderer.Options
        let warnings: [String]
        let usedPercent: Bool
    }

    static func plotData(sweeps: [MRSweep], settings: Settings = .init()) -> PlotData? {
        let valid = sweeps.filter {
            $0.temperatureK.isFinite && !$0.fieldT.isEmpty && $0.fieldT.count == $0.resistanceOhm.count
        }
        guard !valid.isEmpty else { return nil }

        // Sort coldest-to-hottest so coldest sits at the bottom of the stack.
        let sorted = valid.sorted { ($0.temperatureK, $0.device) < ($1.temperatureK, $1.device) }

        var warnings: [String] = []
        var percentResults: [(r0: Double, percent: [Double])?] = []
        for sweep in sorted {
            let mr = RawPlotLoop.mrPercent(field: sweep.fieldT, values: sweep.resistanceOhm)
            percentResults.append(mr)
        }

        let usedPercent = percentResults.allSatisfy { $0 != nil }
        let allFields = sorted.flatMap(\.fieldT)
        let xUnit = settings.displayUnits[.externalMagneticField]
            ?? WorkbenchMagneticFieldDisplayPolicy.preferredUnit(canonicalTeslaValues: allFields).symbol
        let xLabel = WorkbenchPlotDisplayVocabulary.plotLabel(for: .externalMagneticField, displayUnit: xUnit)

        let yLabel: String
        let yValuesPerSweep: [[Double]]
        if usedPercent {
            yLabel = "MR (%)"
            yValuesPerSweep = percentResults.map { $0!.percent }
        } else {
            let largest = sorted.flatMap(\.resistanceOhm).map(abs).max() ?? 0
            let yUnit = settings.displayUnits[.rxx]
                ?? WorkbenchPlotDisplayVocabulary.rawSignalUnit(isVoltage: false, largest: largest)
            yLabel = WorkbenchPlotDisplayVocabulary.plotLabel(for: .rxx, displayUnit: yUnit)
            yValuesPerSweep = sorted.map {
                WorkbenchDisplayUnitSettings.convert($0.resistanceOhm, for: .rxx, to: yUnit)
            }
            let missing = zip(sorted, percentResults).filter { $0.1 == nil }.map { tempLabel($0.0.temperatureK) }
            warnings.append("R(0) unavailable for \(missing.joined(separator: ", ")); plotting recorded resistance instead of MR (%).")
        }

        let rawSeries: [WorkbenchPlotSeries] = sorted.enumerated().map { index, sweep in
            let tLabel = tempLabel(sweep.temperatureK)
            let xVals = WorkbenchDisplayUnitSettings.convert(sweep.fieldT, for: .externalMagneticField, to: xUnit)
            let yVals = yValuesPerSweep[index]
            let meta = WorkbenchSeriesIdentityMetadata.metadata(
                base: ["temperature": tLabel],
                seriesIdentityKey: WorkbenchSeriesIdentityMetadata.seriesIdentityKey(
                    workflowID: WorkflowKey.mr.rawValue,
                    tabKey: "mrVsField",
                    seriesRole: "sweep",
                    stableSemanticID: "\(sweep.device)-\(tLabel)-\(index)"
                )
            )
            return WorkbenchPlotSeries(
                label: sweep.label ?? tLabel,
                x: xVals,
                y: yVals,
                sourceRef: "\(sweep.device)_\(tLabel)",
                metadata: meta
            )
        }

        let stackingPolicy: SeriesStackingPolicy = sorted.count > 1
            ? .uniformGapVertical(gapFraction: settings.minGapFraction)
            : .none
        let plan = SeriesVisualPlanner.plan(
            SeriesVisualPlanningInput(
                series: Array(rawSeries.reversed()),
                visualSeriesOrder: nil,
                hiddenSeriesKeys: [],
                stackingPolicy: stackingPolicy
            )
        )
        warnings.append(contentsOf: plan.warnings)

        var styleParams: [String: String] = [:]
        if let fMin = allFields.min(), let fMax = allFields.max(), fMin < 0, fMax > 0 {
            styleParams["auxVerticalX"] = "0"
        }

        let titleParts = [settings.sampleName, settings.device].filter { !$0.isEmpty }
        let title = titleParts.isEmpty ? "MR" : titleParts.joined(separator: " ")

        let displayPayload = WorkbenchPlotPayload(
            workflowID: WorkflowKey.mr.rawValue,
            workflowDisplayName: "MR",
            title: title,
            axisMapping: WorkbenchAxisMapping(xField: xLabel, yField: yLabel),
            series: plan.displaySeries,
            styleParams: styleParams,
            legendDimension: "Temperature (K)",
            reverseSeriesForLegend: false
        )

        var baseOptions = WorkbenchChartRenderer.Options()
        baseOptions.height = max(baseOptions.height, baseOptions.height + max(0, sorted.count - 6) * 40)

        return PlotData(
            displayPayload: displayPayload,
            baseOptions: baseOptions,
            warnings: warnings,
            usedPercent: usedPercent
        )
    }

    static func render(sweeps: [MRSweep], settings: Settings = .init()) throws -> WorkbenchRenderPipeline.Output? {
        guard let data = plotData(sweeps: sweeps, settings: settings) else { return nil }
        return try WorkbenchRenderPipeline.render(
            WorkbenchRenderPipeline.Input(payload: data.displayPayload, baseOptions: data.baseOptions)
        )
    }

    private static func tempLabel(_ t: Double) -> String {
        t.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(t)) K"
            : String(format: "%.1f K", t)
    }
}
