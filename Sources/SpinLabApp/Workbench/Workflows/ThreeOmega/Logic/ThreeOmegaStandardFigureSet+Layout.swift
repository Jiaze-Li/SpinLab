import Foundation
import SpinLabDomain

/// Layout and drawing of one group of loops: every device of a Sample at one temperature, harmonic and excitation
/// condition. Orders and labels the loops, gives each device its colour (0° is always the first), shifts recorded loops whose
/// offsets differ, and hands the lines to `ThreeOmegaLoopDrawing`. It reads no extraction of a loop and draws no HFE: the fit
/// view's extra lines come from the `fitOverlay` the caller passes (`ThreeOmegaStandardFitView.swift`), and only
/// when that view was asked for.
extension ThreeOmegaStandardFigureSet {

    struct LoopFigures: Sendable {
        var specs: [Spec] = []
        /// Devices whose sweeps have no high-field extrapolation, so the fit view was not drawn.
        var withoutFit: [String] = []
    }

    /// The extra lines (and their curve records) the fit view draws for one loop, given its legend name and colour slot.
    typealias FitOverlay = (Sweep, String, Int) -> (lines: [ThreeOmegaLoopDrawing.Line], curves: [C.Curve])

    /// `measured` holds the loops of every harmonic, so a repeated sweep has one number in the 1ω, 2ω and 3ω figures.
    static func loopFigures(of measured: ThreeOmegaMeasuredCondition, harmonic: Int, facts: SampleFacts, request: Request, fitOverlay: FitOverlay? = nil) -> LoopFigures {
        var made = LoopFigures()
        let condition = measured.only(harmonic: harmonic), numbers = measured.repeatNumbers
        let sweeps = condition.sweeps.sorted { (angle(of: $0.device) ?? .infinity, $0.device, $0.datasetID) < (angle(of: $1.device) ?? .infinity, $1.device, $1.datasetID) }
        let devices = Array(Set(sweeps.map(\.device))).sorted { (angle(of: $0) ?? .infinity, $0) < (angle(of: $1) ?? .infinity, $1) }
        let temperature = (mean(sweeps.map(\.temperatureK)) * 1000).rounded() / 1000
        let current = mean(sweeps.map { abs($0.currentRmsA) })
        let known = sweeps.compactMap(\.frequencyHz)
        let frequency: Double? = known.count == sweeps.count ? mean(known) : nil
        let fitExists = hasFit(sweeps)
        if request.views.contains(.fit), !fitExists { made.withoutFit = devicesWithoutFit(sweeps) }
        let datasets = sweeps.map { C.DatasetRef(id: $0.datasetID, revision: $0.revision) }
        let repeats = devices.map { device in sweeps.filter { $0.device == device }.count }.max() ?? 1
        for view in request.views {
            if view == .fit && !fitExists { continue }
            let id = figureID(["loop", facts.sample.uid, "\(harmonic)", String(format: "%.3f", temperature), devices.joined(separator: ","),
                               String(format: "%.6g", current), frequency.map { String(format: "%.6g", $0) } ?? "-", view.rawValue]
                + sweeps.map { "\($0.datasetID)@\($0.revision)" })
            let drawn = payload(view: view, sweeps: sweeps, numbers: numbers, harmonic: harmonic, temperature: temperature, facts: facts, request: request, fitOverlay: fitOverlay)
            var figure = C.Figure(
                id: id, kind: "loopOverlay", view: view.rawValue, sampleUID: facts.sample.uid, harmonic: harmonic,
                temperatureK: temperature, referenceDevice: nil, device: nil, devices: devices,
                conditions: C.Conditions(currentRmsA: current, frequencyHz: frequency, method: view == .fit ? "HFE" : nil, group: condition.group),
                datasets: datasets, repeats: repeats, unit: drawn.unit, caption: "", image: "figures/\(id).png", data: "figures/\(id).json",
                width: Int((Double(canvasWidth) * pixelScale).rounded()), height: Int((Double(canvasHeight) * pixelScale).rounded()),
                featured: view == .processed
            )
            figure.caption = caption(figure: figure, sweeps: sweeps, devices: devices, facts: facts, shifts: drawn.shifts, unit: drawn.unit, quantity: harmonic == 1 ? .resistance1omega : .resistance3omega, offset: request.offsetGapFraction != nil && view != .fit)
            made.specs.append(Spec(
                figure: figure, payload: drawn.payload,
                data: C.FigureData(
                    figureID: id, kind: "loopOverlay", view: view.rawValue,
                    units: ["field": "T", "signal": "ohm", "temperature": "K"], curves: drawn.curves,
                    sweeps: sweeps.map(sweepFacts), absent: absentNotes(sweeps), notes: (drawn.notes + sweeps.flatMap(\.warnings)).uniqued()
                ),
                fieldRange: facts.fieldRange
            ))
        }
        return made
    }

    private static func payload(
        view: View, sweeps: [Sweep], numbers: [String: Int], harmonic: Int, temperature: Double, facts: SampleFacts, request: Request, fitOverlay: FitOverlay?
    ) -> (payload: WorkbenchPlotPayload, curves: [C.Curve], notes: [String], shifts: [String: Double], unit: String) {
        let shifts = view == .raw ? rawShifts(sweeps) : [:]
        let renderer = ThreeOmegaPlotRenderer()
        var lines: [ThreeOmegaLoopDrawing.Line] = []
        var extra: [ThreeOmegaLoopDrawing.Line] = []
        var curves: [C.Curve] = []
        for sweep in sweeps {
            let number = numbers[sweep.datasetID]
            let name = deviceLabel(sweep.device) + (number.map { " #\($0)" } ?? "")
            let shade = number.flatMap(ThreeOmegaLoopDrawing.shade(ofRepeat:))
            let shift = shifts[sweep.device] ?? 0
            let slot = facts.colorSlot(sweep.device)
            let y = view == .raw ? sweep.raw : sweep.processed
            // The picture may carry a shift (`rawShifts`); the curve values below are exactly as recorded.
            // The legend holds the device name and the number of a repeat; a shift is said in the caption and the notes, in the axis unit.
            // One device is one colour and the plain width; its repeats differ in shade (#1020).
            let metadata = renderer._seriesMetadata(tabKey: "figureSet", seriesRole: "sweep", stableSemanticID: sweep.datasetID)
            lines.append(ThreeOmegaLoopDrawing.Line(
                label: name, field: sweep.field, values: y.map { $0 + shift }, sourceRef: sweep.datasetID,
                metadata: metadata, colorSlot: slot, colorShade: shade
            ))
            // The direction stays in the stored curve values; the picture does not distinguish it.
            let (up, down) = branches(field: sweep.field)
            for (direction, runs) in [("up", up), ("down", down)] {
                for (index, run) in runs.enumerated() {
                    curves.append(C.Curve(
                        role: "sweep", label: name, device: sweep.device, datasetID: sweep.datasetID, revision: sweep.revision,
                        branch: direction, run: index, x: run.map { sweep.field[$0] }, y: run.map { y[$0] }
                    ))
                }
            }
            if view == .fit, let overlay = fitOverlay?(sweep, name, slot) {
                extra += overlay.lines.map { line in
                    var line = line
                    line.colorShade = shade
                    return line
                }
                curves += overlay.curves
            }
        }
        let allLines = lines + extra
        let unit = ThreeOmegaLoopDrawing.resistanceUnit(for: allLines.flatMap(\.values))
        let yQuantity: WorkbenchPhysicalQuantity = harmonic == 1 ? .resistance1omega : .resistance3omega
        let axes = ThreeOmegaLoopDrawing.Axes(fieldUnit: facts.fieldUnit, quantity: yQuantity, unit: unit)
        var series = ThreeOmegaLoopDrawing.series(allLines, axes: axes)
        // The offset is the shared planner's; the fit view keeps the loops where they are so that the lines meet them.
        let offsetApplied = request.offsetGapFraction != nil && view != .fit
        if let gap = request.offsetGapFraction, offsetApplied {
            series = ThreeOmegaLoopDrawing.plan(series, gapFraction: gap).displaySeries
        }
        for index in series.indices { series[index].renderModeLocked = true }
        let devices = Array(Set(sweeps.map(\.device))).sorted { (angle(of: $0) ?? .infinity, $0) < (angle(of: $1) ?? .infinity, $1) }
        let title = "R(\(harmonic)ω), \(devices.map(deviceLabel).joined(separator: ", ")), \(temperatureText(temperature)), \(view.rawValue)"
        let payload = WorkbenchPlotPayload(
            workflowID: WorkflowKey.threeOmega.rawValue, workflowDisplayName: "3w", title: title,
            axisMapping: WorkbenchAxisMapping(
                xField: WorkbenchPlotDisplayVocabulary.plotLabel(for: .externalMagneticField, displayUnit: facts.fieldUnit),
                yField: WorkbenchPlotDisplayVocabulary.plotLabel(for: yQuantity, displayUnit: unit, signalHarmonic: harmonic)
            ),
            series: series,
            // The labels are the figure's own; the legend resolver must not rename them.
            legendDimension: "Device"
        )
        var notes = (offsetApplied ? [offsetNote] : []) + shifts.keys.sorted().map {
            "Raw view: \(deviceLabel($0)) is drawn shifted by \(shiftText(shifts[$0] ?? 0, unit: unit, quantity: yQuantity)) so that the loops can be told apart; the curve values in this file are as recorded."
        }
        return (payload, curves, notes, shifts, unit)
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

    static let offsetNote = "The loops are shifted vertically so that they can be told apart; the vertical axis numbers are not the values of the loops. The curve values in this file are as recorded."

    /// A shift recorded in ohm, said in the unit of the vertical axis (Ω, mΩ or μΩ), so that it reads like the axis numbers.
    static func shiftText(_ ohm: Double, unit: String, quantity: WorkbenchPhysicalQuantity) -> String {
        let shown = WorkbenchDisplayUnitSettings.convert([ohm], for: quantity, to: unit).first ?? ohm
        return String(format: "%+.3g ", shown) + unit
    }

    private static func caption(figure: C.Figure, sweeps: [Sweep], devices: [String], facts: SampleFacts, shifts: [String: Double], unit: String, quantity: WorkbenchPhysicalQuantity, offset: Bool) -> String {
        let counts = devices.map { device -> String in
            let n = sweeps.filter { $0.device == device }.count
            return "\(deviceLabel(device)): \(n) sweep\(n == 1 ? "" : "s")"
        }.joined(separator: ", ")
        let shows: String
        switch figure.view {
        case "raw": shows = shifts.isEmpty ? "as recorded" : "as recorded, each device shifted by one constant (" + shifts.keys.sorted().map { "\(deviceLabel($0)) by \(shiftText(shifts[$0] ?? 0, unit: unit, quantity: quantity))" }.joined(separator: ", ") + ") because their offsets differ"
        case "processed": shows = "centred, linear background removed"
        default: shows = "processed, with the high-field extrapolation lines (HFE)"
        }
        var text = "\(facts.sample.name): R(\(figure.harmonic)ω) of \(devices.map(deviceLabel).joined(separator: ", ")) at "
            + "\(temperatureText(figure.temperatureK ?? 0)), \(shows). Both field directions are drawn. \(counts)."
        if figure.repeats > 1 { text += " The numbers #1, #2 tell the sweeps of a device apart; they are not the order of measurement." }
        if offset { text += " The loops are shifted vertically so that they can be told apart; the vertical axis numbers are not their values." }
        if let current = figure.conditions.currentRmsA { text += String(format: " I = %.4g mA rms", current * 1000) }
        if let f = figure.conditions.frequencyHz { text += String(format: ", f = %.4g Hz", f) }
        return text + "."
    }
}

extension Array where Element: Hashable {
    fileprivate func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
