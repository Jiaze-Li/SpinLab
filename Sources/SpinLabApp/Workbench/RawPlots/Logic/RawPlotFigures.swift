import Foundation
import SpinLabDomain

/// Turns one table into its raw-value figures: one horizontal axis per stretch of unchanged conditions, one figure per
/// recorded signal, the recorded numbers as they are. Nothing is judged or marked for review (#936).
enum RawPlotFigures {
    typealias Quantity = RawPlotTable.Quantity

    /// Changing how a figure is drawn needs a new number, so that stored figures are drawn again.
    static let methodVersion = 6

    /// What the Library says about the measurement.
    struct Context: Sendable {
        var sampleName: String
        var workflowID: String?
        var device: String?
        var temperatureK: Double?
        var temperatureOrigin: String? = nil

        static func usesTemperaturePriority(_ id: String?) -> Bool {
            guard let id else { return false }
            return WorkflowKey.isSame(id, "ahe") || WorkflowKey.isSame(id, "MR")
        }

        /// Only AHE and MR: never label a temperature sweep with one temperature.
        func fixedTemperature(axis: Quantity, measured: Double?) -> (kelvin: Double?, origin: String?) {
            guard axis != .temperature else { return (nil, nil) }
            if temperatureOrigin == "person", let temperatureK { return (temperatureK, "person") }
            if let measured { return (measured, "file") }
            guard let temperatureK else { return (nil, nil) }
            return (temperatureK, temperatureOrigin)
        }
    }

    struct Figure: Sendable {
        var signal: String
        var harmonic: Int?
        var component: SignalComponent?
        var x: Quantity
        var segment: Int
        var segments: Int
        var held: [Quantity: Double]
        /// The drawn points in canonical units (T, K, mA, …; V or Ω), in the order they were recorded.
        var xValues: [Double]
        var yValues: [Double]
        var harmonicOrigin: String?
        /// Only for a field sweep.
        var loop: RawPlotRecord.Loop?
        var mrR0: Double? = nil
        var mrPercent: [Double]? = nil
        var ivFit: RawPlotRecord.LinearFit? = nil
        var points: Int { xValues.count }
        var payload: WorkbenchPlotPayload
    }

    static func build(_ table: RawPlotTable, context: Context) -> (figures: [Figure], notDrawn: [String]) {
        let split = RawPlotSplitter.split(table)
        guard !split.segments.isEmpty else { return ([], ["没有找到在扫的量（磁场、温度、角度、电流都没有连续变化）"]) }
        guard !table.signals.isEmpty else { return ([], ["这个样品的通道没有读数"]) }
        var figures: [Figure] = [], notDrawn: [String] = []
        for (index, segment) in split.segments.enumerated() {
            var held: [Quantity: Double] = [:]
            for (quantity, values) in table.held where quantity != segment.x { held[quantity] = RawPlotSplitter.median(Array(values[segment.rows])) }
            for signal in table.signals {
                let rows = segment.rows.filter { signal.values[$0].isFinite && (table.held[segment.x]?[$0].isFinite ?? false) }
                guard !rows.isEmpty else {
                    notDrawn.append("\(signal.name)\(split.segments.count > 1 ? "（第 \(index + 1) 段）" : "") 没有读数")
                    continue
                }
                let values = rows.map { signal.values[$0] }, sweep = rows.map { table.held[segment.x]![$0] }
                let isLongitudinalMR: Bool = {
                    if case .resistance(.longitudinal) = signal.kind { return true }
                    return WorkflowKey.mr.matches(context.workflowID) && !signal.isVoltage
                }()
                let (resolvedHarmonic, resolvedHarmonicOrigin) = Self.segmentHarmonic(for: signal, rows: rows)
                var resolvedSignal = signal
                resolvedSignal.harmonic = resolvedHarmonic
                resolvedSignal.harmonicOrigin = resolvedHarmonicOrigin
                let mr = (segment.x == .field && isLongitudinalMR) ? RawPlotLoop.mrPercent(field: sweep, values: values) : nil
                let ivFit = segment.x == .current ? RawPlotLoop.ivLinearFit(current: sweep, values: values) : nil
                figures.append(Figure(
                    signal: resolvedSignal.name, harmonic: resolvedHarmonic, component: resolvedSignal.component, x: segment.x,
                    segment: index + 1, segments: split.segments.count, held: held, xValues: sweep, yValues: values,
                    harmonicOrigin: resolvedHarmonicOrigin,
                    loop: segment.x != .field ? nil : RawPlotLoop.measure(
                        field: sweep, values: values, isVoltage: resolvedSignal.isVoltage, currentA: held[.current].map { $0 * 1e-3 }
                    ),
                    mrR0: mr?.r0,
                    mrPercent: mr?.percent,
                    ivFit: ivFit,
                    payload: payload(
                        x: sweep, values: values, quantity: segment.x, signal: resolvedSignal, held: held,
                        basis: table.currentBasis, context: context
                    )
                ))
            }
        }
        return (figures, unique(notDrawn))
    }

    /// Resolves a signal's harmonic for one segment: if the file's own harmonic column records a unique positive integer `n`
    /// matching the mapping (or unmapped), provenance is `"file"`; otherwise falls back to the mapped harmonic.
    private static func segmentHarmonic(for signal: RawPlotTable.Signal, rows: [Int]) -> (Int?, String?) {
        if let column = signal.recordedHarmonicColumn {
            var unique: Int?
            var valid = true
            for row in rows where row < column.count {
                let value = column[row]
                guard value.isFinite else { continue }
                guard value >= 1, value.rounded() == value else { valid = false; break }
                let order = Int(value)
                if let existing = unique, existing != order { valid = false; break }
                unique = order
            }
            if valid, let n = unique, signal.harmonic == nil || signal.harmonic == n {
                return (n, "file")
            }
        }
        return (signal.harmonic, signal.harmonicOrigin)
    }

    /// The confirmed workflow; a 3ω file whose highest recorded harmonic is the second is a `2w` one.
    static func method(workflowID: String?, harmonics: [Int?]) -> String {
        guard WorkflowKey.threeOmega.matches(workflowID) else { return workflowID ?? "unknown" }
        return harmonics.compactMap { $0 }.max() == 2 ? "2w" : WorkflowKey.threeOmega.rawValue
    }

    private static func unique(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0).inserted }
    }

    // MARK: Drawing

    private static func payload(
        x: [Double], values: [Double], quantity: Quantity, signal: RawPlotTable.Signal, held: [Quantity: Double], basis: AmplitudeBasis?,
        context: Context
    ) -> WorkbenchPlotPayload {
        typealias Units = WorkbenchDisplayUnitSettings
        let axis: WorkbenchPhysicalQuantity
        var xUnit: String?
        switch quantity {
        case .field:
            axis = .externalMagneticField
            xUnit = WorkbenchMagneticFieldDisplayPolicy.preferredUnit(canonicalTeslaValues: x).symbol
        case .temperature: axis = .temperature
        case .angle: axis = .angleOffset
        case .current, .frequency, .harmonicPass: axis = .current
        }
        // Currents are kept in mA and frequencies in Hz here; both are drawn in that unit.
        let isPlain = quantity == .current || quantity == .frequency || quantity == .harmonicPass
        let xLabel: String
        switch quantity {
        case .current: xLabel = "Current (mA\(basis == .rms ? ", RMS" : basis == .peak ? ", peak" : ""))"
        case .frequency, .harmonicPass: xLabel = "Frequency (Hz)"
        case .angle: xLabel = "Sample position (deg)"
        case .field, .temperature: xLabel = WorkbenchPlotDisplayVocabulary.plotLabel(for: axis, displayUnit: xUnit)
        }
        let largest = values.map(abs).max() ?? 0
        let yUnit = WorkbenchPlotDisplayVocabulary.rawSignalUnit(isVoltage: signal.isVoltage, largest: largest)
        let series = WorkbenchPlotSeries(
            label: signal.name, x: isPlain ? x : Units.convert(x, for: axis, to: xUnit),
            y: Units.convert(values, for: signal.isVoltage ? .voltage : .rxx, to: yUnit),
            renderMode: values.count < 60 ? .lineAndScatter : .line, renderModeLocked: true, lineWidth: 1.6, metadata: [ThreeOmegaLoopDrawing.legendHiddenKey: "1"]
        )
        return WorkbenchPlotPayload(
            workflowID: context.workflowID ?? "raw", workflowDisplayName: "Raw values",
            title: title(signal: signal, quantity: quantity, held: held, context: context),
            axisMapping: WorkbenchAxisMapping(xField: xLabel, yField: signal.axisLabel(unit: yUnit)), series: [series]
        )
    }

    /// Sample, device, temperature and the recorded signal.
    private static func title(
        signal: RawPlotTable.Signal, quantity: Quantity, held: [Quantity: Double], context: Context
    ) -> String {
        var parts = [context.sampleName]
        if let device = context.device { parts.append(device.replacingOccurrences(of: "deg", with: "°")) }
        let fixed = Context.usesTemperaturePriority(context.workflowID)
            ? context.fixedTemperature(axis: quantity, measured: held[.temperature]).kelvin
            : (context.temperatureK ?? held[.temperature])
        if quantity != .temperature, let temperature = fixed { parts.append("\(number(temperature)) K") }
        if quantity != .field, let field = held[.field], abs(field) > 0.01 { parts.append("\(number(field)) T") }
        let isLockInColumn = signal.name.hasPrefix("sr830_")
        parts.append(isLockInColumn ? "\(signal.instrument.uppercased().replacingOccurrences(of: "_", with: "-")) \(signal.component?.rawValue.uppercased() ?? "")" : signal.name)
        return parts.joined(separator: "  ")
    }

    static func number(_ value: Double) -> String { String(format: "%.4g", value) }
}

private extension RawPlotTable.Signal {
    var isVoltage: Bool { if case .voltage = kind { true } else { false } }

    func axisLabel(unit: String) -> String {
        switch kind {
        case .voltage: return WorkbenchPlotDisplayVocabulary.rawVoltageLabel(harmonic: harmonic, component: component, unit: unit)
        case .resistance(.longitudinal): return WorkbenchPlotDisplayVocabulary.plotLabel(for: .rxx, displayUnit: unit)
        case .resistance(.transverse): return WorkbenchPlotDisplayVocabulary.plotLabel(for: .rxy, displayUnit: unit)
        case .resistance: return "R (\(unit))"
        }
    }
}
