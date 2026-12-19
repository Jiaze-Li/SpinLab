import Foundation
import SpinLabDomain

/// The loop figures: the 0° device against one other device at one temperature, harmonic and excitation condition.
extension ThreeOmegaStandardFigureSet {

    struct LoopFigures: Sendable {
        var specs: [Spec] = []
        /// Devices whose sweeps have no high-field extrapolation, so the fit view was not drawn.
        var withoutFit: [String] = []
    }

    static func loopFigures(
        group: [Sweep], reference: String, device: String, harmonic: Int, facts: SampleFacts, views: [View],
        settings: ThreeOmegaSampleComparison.Settings
    ) -> LoopFigures {
        var made = LoopFigures()
        let refSweeps = group.filter { $0.device == reference }.sorted { $0.datasetID < $1.datasetID }
        // A Sample with only a 0° device is drawn alone: its device is the reference and nothing is compared with it.
        let otherSweeps = device == reference ? [] : group.filter { $0.device == device }.sorted { $0.datasetID < $1.datasetID }
        let all = refSweeps + otherSweeps
        let temperature = (mean(all.map(\.temperatureK)) * 1000).rounded() / 1000
        let current = mean(all.map { abs($0.currentRmsA) })
        let known = all.compactMap(\.frequencyHz)
        let frequency: Double? = known.count == all.count ? mean(known) : nil
        let fitExists = all.allSatisfy(\.hasFit)
        if !fitExists {
            made.withoutFit = Array(Set(all.filter { !$0.hasFit }.map { deviceLabel($0.device) }))
        }
        let datasets = all.map { C.DatasetRef(id: $0.datasetID, revision: $0.revision) }
        let repeats = max(refSweeps.count, otherSweeps.count)
        for view in views {
            if view == .fit && !fitExists { continue }
            let id = figureID(["loop", facts.sample.uid, "\(harmonic)", String(format: "%.3f", temperature), reference, device,
                               String(format: "%.6g", current), frequency.map { String(format: "%.6g", $0) } ?? "-", view.rawValue]
                + all.map { "\($0.datasetID)@\($0.revision)" })
            let drawn = payload(view: view, reference: refSweeps, other: otherSweeps, harmonic: harmonic, temperature: temperature, facts: facts)
            let conditions = C.Conditions(currentRmsA: current, frequencyHz: frequency, method: view == .fit ? "HFE" : nil)
            var figure = C.Figure(
                id: id, kind: "loopOverlay", view: view.rawValue, sampleUID: facts.sample.uid, harmonic: harmonic,
                temperatureK: temperature, referenceDevice: reference, device: device, conditions: conditions, datasets: datasets,
                repeats: repeats, unit: "Ω", caption: "", image: "figures/\(id).png", data: "figures/\(id).json",
                width: Int((Double(canvasWidth) * pixelScale).rounded()), height: Int((Double(canvasHeight) * pixelScale).rounded()),
                featured: view == .processed
            )
            figure.caption = caption(figure: figure, reference: refSweeps, other: otherSweeps, facts: facts)
            made.specs.append(Spec(
                figure: figure, payload: drawn.payload,
                data: C.FigureData(
                    figureID: id, kind: "loopOverlay", view: view.rawValue,
                    units: ["field": "T", "signal": "ohm", "temperature": "K"], curves: drawn.curves,
                    sweeps: all.map(sweepFacts), absent: absentNotes(all), notes: (drawn.notes + all.flatMap(\.warnings)).uniqued()
                ),
                fieldRange: facts.fieldRange
            ))
        }
        return made
    }

    // MARK: Drawing

    /// One sweep keeps the plain width. Repeats keep the device colour and differ in width: the first is the widest and
    /// each later one is drawn on top of it, thinner, so every repeat stays visible in the curve and in the legend.
    static func repeatLineWidth(number: Int, of count: Int) -> Double {
        count > 1 ? max(1.6, 4.5 - 1.2 * Double(number)) : 2.0
    }

    private static func payload(
        view: View, reference: [Sweep], other: [Sweep], harmonic: Int, temperature: Double, facts: SampleFacts
    ) -> (payload: WorkbenchPlotPayload, curves: [C.Curve], notes: [String]) {
        let fieldUnit = facts.fieldUnit
        let shifts = view == .raw ? rawShifts(reference + other) : [:]
        let renderer = ThreeOmegaPlotRenderer()
        var series: [WorkbenchPlotSeries] = []
        var curves: [C.Curve] = []
        func shown(_ field: [Double]) -> [Double] { WorkbenchDisplayUnitSettings.convert(field, for: .externalMagneticField, to: fieldUnit) }
        func add(_ sweeps: [Sweep]) {
            for (number, sweep) in sweeps.enumerated() {
                let shift = shifts[sweep.device] ?? 0
                let name = deviceLabel(sweep.device) + (sweeps.count > 1 ? " #\(number + 1)" : "")
                let legendName = shifts[sweep.device] == nil ? name : "\(name), shifted by \(shiftText(shift))"
                let slot = facts.colorSlot(sweep.device)
                let y = view == .raw ? sweep.raw : sweep.processed
                // The picture may carry a shift (`rawShifts`); the curve values below are exactly as recorded.
                let drawnY = y.map { $0 + shift }
                let (up, down) = branches(field: sweep.field)
                for (direction, runs) in [("up", up), ("down", down)] {
                    guard !runs.isEmpty else { continue }
                    var x: [Double] = [], v: [Double] = []
                    for (index, run) in runs.enumerated() {
                        if index > 0 { x.append(.nan); v.append(.nan) }
                        x += run.map { sweep.field[$0] }
                        v += run.map { drawnY[$0] }
                        curves.append(C.Curve(
                            role: "sweep", label: "\(name) \(direction)", device: sweep.device, datasetID: sweep.datasetID,
                            revision: sweep.revision, branch: direction, run: index, x: run.map { sweep.field[$0] }, y: run.map { y[$0] }
                        ))
                    }
                    series.append(WorkbenchPlotSeries(
                        label: "\(legendName) \(direction)", x: shown(x), y: v, sourceRef: sweep.datasetID, renderModeLocked: true,
                        lineWidth: repeatLineWidth(number: number, of: sweeps.count),
                        metadata: renderer._seriesMetadata(tabKey: "figureSet", seriesRole: "sweep", stableSemanticID: "\(sweep.datasetID)|\(direction)"),
                        colorSlot: slot, dashed: direction == "down"
                    ))
                }
                if view == .fit, let lines = sweep.lines, let hMax = sweep.field.max(), let hMin = sweep.field.min() {
                    // From the field where the fit starts to zero field: the intercepts are what is extrapolated.
                    let positive = [0, hMax], negative = [hMin, 0]
                    let x = positive + [.nan] + negative
                    let v = positive.map { lines.positiveSlope * $0 + lines.positiveIntercept } + [.nan]
                        + negative.map { lines.negativeSlope * $0 + lines.negativeIntercept }
                    series.append(WorkbenchPlotSeries(
                        label: "\(name) HFE", x: shown(x), y: v, sourceRef: sweep.datasetID, renderMode: .lineAndScatter, renderModeLocked: true, lineWidth: 1.2,
                        metadata: renderer._seriesMetadata(tabKey: "figureSet", seriesRole: "hfe", stableSemanticID: "\(sweep.datasetID)|hfe"),
                        colorSlot: slot
                    ))
                    curves.append(C.Curve(
                        role: "hfe", label: "\(name) HFE", device: sweep.device, datasetID: sweep.datasetID, revision: sweep.revision,
                        branch: "positive", run: nil, x: positive, y: positive.map { lines.positiveSlope * $0 + lines.positiveIntercept }
                    ))
                    curves.append(C.Curve(
                        role: "hfe", label: "\(name) HFE", device: sweep.device, datasetID: sweep.datasetID, revision: sweep.revision,
                        branch: "negative", run: nil, x: negative, y: negative.map { lines.negativeSlope * $0 + lines.negativeIntercept }
                    ))
                }
            }
        }
        add(reference)
        add(other)
        let yQuantity: WorkbenchPhysicalQuantity = harmonic == 1 ? .resistance1omega : .resistance3omega
        let compared = other.isEmpty ? deviceLabel(reference.first?.device ?? "")
            : "\(deviceLabel(reference.first?.device ?? "")) and \(deviceLabel(other.first?.device ?? ""))"
        let title = "R(\(harmonic)ω), \(compared), \(temperatureText(temperature)), \(view.rawValue)"
        let payload = WorkbenchPlotPayload(
            workflowID: WorkflowKey.threeOmega.rawValue, workflowDisplayName: "3w", title: title,
            axisMapping: WorkbenchAxisMapping(
                xField: WorkbenchPlotDisplayVocabulary.plotLabel(for: .externalMagneticField, displayUnit: fieldUnit),
                yField: WorkbenchPlotDisplayVocabulary.plotLabel(for: yQuantity, displayUnit: nil, signalHarmonic: harmonic)
            ),
            series: series,
            // The labels are the figure's own; the legend resolver must not rename them.
            legendDimension: "Device and field direction"
        )
        let notes = shifts.keys.sorted().map {
            "Raw view: \(deviceLabel($0)) is drawn shifted by \(shiftText(shifts[$0] ?? 0)) so that the loops can be told apart; the curve values in this file are as recorded."
        }
        return (payload, curves, notes)
    }

    /// A raw overlay whose devices carry different constant offsets shows flat lines. Only then (the tallest loop fills
    /// less than 15% of the plot height) each device is shifted by one constant, so that its loops, up and down and every
    /// repeat, keep their place relative to one another and the loops are centred on zero. Returns the shift per device,
    /// empty when the picture reads as recorded.
    static func rawShifts(_ sweeps: [Sweep]) -> [String: Double] {
        var range: [String: (low: Double, high: Double)] = [:]
        for sweep in sweeps {
            let finite = sweep.raw.filter(\.isFinite)
            guard let low = finite.min(), let high = finite.max() else { continue }
            let known = range[sweep.device]
            range[sweep.device] = (min(known?.low ?? low, low), max(known?.high ?? high, high))
        }
        guard range.count > 1, let low = range.values.map(\.low).min(), let high = range.values.map(\.high).max(), high > low else { return [:] }
        let tallest = range.values.map { $0.high - $0.low }.max() ?? 0
        guard tallest < 0.15 * (high - low) else { return [:] }
        return range.mapValues { -($0.low + $0.high) / 2 }
    }

    static func shiftText(_ ohm: Double) -> String { String(format: "%+.3g Ω", ohm) }

    private static func caption(figure: C.Figure, reference: [Sweep], other: [Sweep], facts: SampleFacts) -> String {
        let count: ([Sweep]) -> String = { sweeps in
            "\(deviceLabel(sweeps.first?.device ?? "")): \(sweeps.count) sweep\(sweeps.count == 1 ? "" : "s")"
        }
        let shifts = figure.view == "raw" ? rawShifts(reference + other) : [:]
        let shows: String
        switch figure.view {
        case "raw": shows = shifts.isEmpty ? "as recorded" : "as recorded, each device shifted by one constant (" + shifts.keys.sorted().map { "\(deviceLabel($0)) by \(shiftText(shifts[$0] ?? 0))" }.joined(separator: ", ") + ") because their offsets differ"
        case "processed": shows = "centred, linear background removed"
        default: shows = "processed, with the high-field extrapolation lines (HFE) that give R_AHE"
        }
        let who = other.isEmpty ? "\(deviceLabel(figure.referenceDevice ?? "")) alone"
            : "\(deviceLabel(figure.referenceDevice ?? "")) and \(deviceLabel(figure.device ?? ""))"
        var text = "\(facts.sample.name): R(\(figure.harmonic)ω) of \(who) at "
            + "\(temperatureText(figure.temperatureK ?? 0)), \(shows). Solid: field up, dashed: field down. \(other.isEmpty ? count(reference) : "\(count(reference)), \(count(other))")."
        if let current = figure.conditions.currentRmsA { text += String(format: " I = %.4g mA rms", current * 1000) }
        if let f = figure.conditions.frequencyHz { text += String(format: ", f = %.4g Hz", f) }
        return text + "."
    }

    static func sweepFacts(_ s: Sweep) -> C.SweepFacts {
        C.SweepFacts(
            datasetID: s.datasetID, revision: s.revision, device: s.device, temperatureK: s.temperatureK, currentRmsA: s.currentRmsA,
            frequencyHz: s.frequencyHz, raheHFEOhm: s.raheHFEOhm, raheWAOhm: s.raheWAOhm, hcT: s.hcT, warnings: s.warnings
        )
    }

    static func absentNotes(_ sweeps: [Sweep]) -> [String] {
        sweeps.flatMap { s -> [String] in
            var out: [String] = []
            if s.raheHFEOhm == nil { out.append("\(s.datasetID): R_AHE(\(s.harmonic)ω) by HFE does not exist (too few high-field points); the window average is not used in its place") }
            if s.hcT == nil { out.append("\(s.datasetID): Hc(\(s.harmonic)ω) does not exist (no single midpoint crossing in each field direction)") }
            return out
        }
    }
}

extension Array where Element: Hashable {
    fileprivate func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
