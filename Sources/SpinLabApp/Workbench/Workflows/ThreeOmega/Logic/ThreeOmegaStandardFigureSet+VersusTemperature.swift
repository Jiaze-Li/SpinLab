import Foundation
import SpinLabDomain

/// R_AHE and Hc against temperature for one Sample and harmonic, every device, through `ThreeOmegaSampleComparison`. Only
/// drawn when the request asks for it (`Request.versusTemperature`).
extension ThreeOmegaStandardFigureSet {

    static func addVersusTemperature(
        facts: SampleFacts, settings: ThreeOmegaSampleComparison.Settings, into output: inout Output
    ) {
        for harmonic in standardHarmonics {
            // The 1ω control takes each Dataset once; a device's name must be known to compare it.
            let sweeps = facts.reads.compactMap { $0.device == nil ? nil : $0.outcome(harmonic).sweep }.filter { $0.extraction != nil }
            guard !sweeps.isEmpty else { continue }
            let quantities: [ThreeOmegaSampleComparison.Quantity] = harmonic == 1 ? [.rahe1omega, .hc1omega] : [.rahe3omega, .hcNomega]
            for quantity in quantities {
                if let spec = versusTemperature(quantity, harmonic: harmonic, sweeps: sweeps, facts: facts, settings: settings) {
                    output.figures.append(spec)
                }
            }
        }
    }

    private static func versusTemperature(
        _ quantity: ThreeOmegaSampleComparison.Quantity, harmonic: Int, sweeps: [Sweep], facts: SampleFacts,
        settings: ThreeOmegaSampleComparison.Settings
    ) -> Spec? {
        let results = sweeps.compactMap { $0.extraction?.result }
        let comparison = ThreeOmegaPlotComputation.comparison(quantity, sweeps: results, method: .highField, settings: settings)
        guard !comparison.deviceSeries.isEmpty else { return nil }
        let isHc = quantity.isCoerciveField
        let byRef = Dictionary(sweeps.compactMap { s in s.extraction.map { ($0.result.stableSourceRef, s) } }, uniquingKeysWith: { a, _ in a })
        let allValues = comparison.deviceSeries.flatMap { $0.points.map(\.value) }
        let hcUnit = WorkbenchMagneticFieldDisplayPolicy.preferredUnit(values: allValues, sourceUnit: .tesla).symbol
        let yQuantity: WorkbenchPhysicalQuantity = isHc ? .coerciveField : (harmonic == 1 ? .rahe1omega : .rahe3omega)
        let yUnit: String? = isHc ? hcUnit : nil
        let renderer = ThreeOmegaPlotRenderer()
        var series: [WorkbenchPlotSeries] = []
        var curves: [C.Curve] = []
        var used: [Sweep] = []
        for item in comparison.deviceSeries {
            // The device's own name, then the current and frequency when the Sample has more than one.
            let label = deviceLabel(item.device) + String(ThreeOmegaSampleComparison.seriesText(item, comparison).dropFirst(item.device.count))
            let ordered = item.points.sorted { ($0.temperatureK, $0.sourceRef) < ($1.temperatureK, $1.sourceRef) }
            used += ordered.compactMap { byRef[$0.sourceRef] }
            // A device measured more than once at a temperature: every repeat is a point and nothing joins two of them
            // (a line would run vertically at that temperature and the trend would start from whichever came last).
            let hasRepeats = !(comparison.repeatsBySeries[item] ?? []).isEmpty
            series.append(WorkbenchPlotSeries(
                label: label,
                x: ordered.map(\.temperatureK),
                y: WorkbenchDisplayUnitSettings.convert(ordered.map(\.value), for: yQuantity, to: yUnit),
                sourceRef: nil, renderMode: hasRepeats ? .scatter : .lineAndScatter, renderModeLocked: true, lineWidth: 1.6,
                metadata: renderer._seriesMetadata(tabKey: "figureSet", seriesRole: "series", stableSemanticID: "\(quantity)|\(label)"),
                colorSlot: facts.colorSlot(item.device)
            ))
            for p in ordered {
                curves.append(C.Curve(
                    role: "point", label: label, device: item.device, datasetID: byRef[p.sourceRef]?.datasetID,
                    revision: byRef[p.sourceRef]?.revision, branch: nil, run: nil, x: [p.temperatureK], y: [p.value]
                ))
            }
        }
        let datasets = Array(Set(used.map { C.DatasetRef(id: $0.datasetID, revision: $0.revision) })).sorted { $0.id < $1.id }
        let name = isHc ? "Hc" : "R_AHE"
        let kind = isHc ? "hcVsT" : "raheVsT"
        let id = figureID([kind, facts.sample.uid, "\(harmonic)"] + datasets.map { "\($0.id)@\($0.revision ?? 0)" })
        let repeats = comparison.repeatsBySeries.values.flatMap { $0 }.map(\.count).max() ?? 1
        let unit = isHc ? hcUnit : "Ω"
        let payload = WorkbenchPlotPayload(
            workflowID: WorkflowKey.threeOmega.rawValue, workflowDisplayName: "3w",
            title: isHc ? "Hc(\(harmonic)ω) against temperature" : "R_AHE(\(harmonic)ω) against temperature, HFE",
            axisMapping: WorkbenchAxisMapping(
                xField: WorkbenchPlotDisplayVocabulary.plotLabel(for: .temperature, displayUnit: nil),
                yField: WorkbenchPlotDisplayVocabulary.plotLabel(for: yQuantity, displayUnit: yUnit, signalHarmonic: harmonic)
            ),
            series: series, legendDimension: "Device"
        )
        var absent = comparison.missingFitItems.map {
            "\(deviceLabel($0.device)) at \(temperatureText($0.temperatureK)): R_AHE(\(harmonic)ω) by HFE does not exist (\(byRef[$0.sourceRef]?.extraction?.hfeReason ?? "not extracted")); the window average is not used in its place"
        }
        if isHc {
            absent += sweeps.filter { (harmonic == 1 ? $0.extraction?.result.hc1omega : $0.extraction?.result.hc3omega) == nil }.map {
                "\(deviceLabel($0.device)) at \(temperatureText($0.temperatureK)): Hc(\(harmonic)ω) does not exist (no single midpoint crossing in each field direction)"
            }
        }
        let notes = ThreeOmegaSampleComparison.notes(comparison, view: .byDevice)
        var figure = C.Figure(
            id: id, kind: kind, view: isHc ? "processed" : "fit", sampleUID: facts.sample.uid, harmonic: harmonic, temperatureK: nil,
            referenceDevice: facts.reference, device: nil,
            conditions: C.Conditions(currentRmsA: comparison.hasMultipleCurrents ? nil : mean(used.map { abs($0.currentRmsA) }),
                                     frequencyHz: nil, method: isHc ? nil : "HFE"),
            datasets: datasets, repeats: repeats, unit: unit, caption: "", image: "figures/\(id).png", data: "figures/\(id).json",
            width: Int((Double(canvasWidth) * pixelScale).rounded()), height: Int((Double(canvasHeight) * pixelScale).rounded()),
            featured: false
        )
        figure.caption = "\(facts.sample.name): \(name)(\(harmonic)ω) against temperature for every device"
            + (isHc ? ", from the processed loops." : ", by high-field extrapolation (HFE); a temperature with no HFE is absent, never filled with the window average.")
            + (repeats > 1 ? " Repeated sweeps are all drawn as points; a device with repeats has no joining line." : "")
        return Spec(
            figure: figure, payload: payload,
            data: C.FigureData(
                figureID: id, kind: kind, view: figure.view,
                units: ["temperature": "K", "value": isHc ? "T" : "ohm"], curves: curves, sweeps: used.map(sweepFacts), absent: absent, notes: notes
            ),
            fieldRange: facts.fieldRange
        )
    }

}
