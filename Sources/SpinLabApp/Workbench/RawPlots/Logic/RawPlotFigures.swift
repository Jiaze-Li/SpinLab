import Foundation
import SpinLabDomain

/// Turns one table into its raw-value figures: one horizontal axis per stretch of unchanged conditions, one figure per
/// recorded signal, the recorded numbers as they are. Nothing is judged by its noise: a figure that looks doubtful is
/// drawn like any other and marked 待核对 with the reason.
enum RawPlotFigures {
    typealias Quantity = RawPlotTable.Quantity

    /// Changing how a figure is drawn or marked needs a new number, so that stored figures are drawn again.
    static let methodVersion = 3
    static let reviewMark = "待核对"

    /// What the Library says about the measurement.
    struct Context: Sendable {
        var sampleName: String
        var workflowID: String?
        var device: String?
        var temperatureK: Double?
        /// Doubts that come with the file itself, for every figure of it.
        var review: [String] = []

        var recordsHarmonics: Bool { WorkflowKey.threeOmega.matches(workflowID) }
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
        var points: Int { xValues.count }
        var review: [String]
        var payload: WorkbenchPlotPayload
    }

    static func build(_ table: RawPlotTable, context: Context) -> (figures: [Figure], notDrawn: [String]) {
        let split = RawPlotSplitter.split(table)
        guard !split.segments.isEmpty else { return ([], ["没有找到在扫的量（磁场、温度、角度、电流都没有连续变化）"]) }
        guard !table.signals.isEmpty else { return ([], ["这个样品的通道没有读数"]) }
        var figures: [Figure] = [], notDrawn: [String] = []
        for (index, segment) in split.segments.enumerated() {
            let xs = Array((table.held[segment.x] ?? [])[segment.rows])
            var held: [Quantity: Double] = [:]
            for (quantity, values) in table.held where quantity != segment.x { held[quantity] = RawPlotSplitter.median(Array(values[segment.rows])) }
            let shared = context.review + table.review + review(of: segment, x: xs, held: held, split: split, table: table, context: context)
            for signal in table.signals {
                let rows = segment.rows.filter { signal.values[$0].isFinite && (table.held[segment.x]?[$0].isFinite ?? false) }
                guard !rows.isEmpty else {
                    notDrawn.append("\(signal.name)\(split.segments.count > 1 ? "（第 \(index + 1) 段）" : "") 没有读数")
                    continue
                }
                let values = rows.map { signal.values[$0] }, sweep = rows.map { table.held[segment.x]![$0] }
                let reasons = unique(shared + signal.review + review(of: signal, rows: rows, values: values, table: table, context: context))
                figures.append(Figure(
                    signal: signal.name, harmonic: signal.harmonic, component: signal.component, x: segment.x,
                    segment: index + 1, segments: split.segments.count, held: held, xValues: sweep, yValues: values,
                    harmonicOrigin: signal.harmonicOrigin,
                    loop: segment.x != .field ? nil : RawPlotLoop.measure(
                        field: sweep, values: values, isVoltage: signal.isVoltage, currentA: held[.current].map { $0 * 1e-3 }
                    ), review: reasons,
                    payload: payload(
                        x: sweep, values: values, quantity: segment.x, signal: signal, held: held,
                        basis: table.currentBasis, context: context, marked: !reasons.isEmpty
                    )
                ))
            }
        }
        return (figures, unique(notDrawn))
    }

    /// The confirmed workflow; a 3ω file whose highest recorded harmonic is the second is a `2w` one.
    static func method(workflowID: String?, harmonics: [Int?]) -> String {
        guard WorkflowKey.threeOmega.matches(workflowID) else { return workflowID ?? "unknown" }
        return harmonics.compactMap { $0 }.max() == 2 ? "2w" : WorkflowKey.threeOmega.rawValue
    }

    // MARK: Doubts

    private static func review(
        of segment: RawPlotSplitter.Segment, x: [Double], held: [Quantity: Double], split: RawPlotSplitter.Result, table: RawPlotTable, context: Context
    ) -> [String] {
        var reasons: [String] = []
        if split.leftover * 10 > table.rowCount { reasons.append("有 \(split.leftover) 行不属于任何一次扫描，没有画") }
        if let rows = split.glitches[.frequency] { reasons.append("有 \(rows) 行频率短暂跳变") }
        if let rows = split.glitches[.current] { reasons.append("有 \(rows) 行电流短暂跳变") }
        if segment.x == .field, [WorkflowKey.threeOmega, .ahe].contains(where: { $0.matches(context.workflowID) }), !returns(x) { reasons.append("磁场没有扫回来") }
        if let named = context.temperatureK, let measured = held[.temperature], abs(named - measured) > max(1, 0.05 * named) {
            reasons.append("确认的温度是 \(number(named)) K，文件里是 \(number(measured)) K")
        }
        return reasons
    }

    private static func review(
        of signal: RawPlotTable.Signal, rows: [Int], values: [Double], table: RawPlotTable, context: Context
    ) -> [String] {
        var reasons: [String] = []
        if rows.count < RawPlotSplitter.minimumRows { reasons.append("只有 \(rows.count) 个点") }
        if values.count > 1, values.allSatisfy({ $0 == values[0] }) { reasons.append("读数全程不变") }
        guard case .voltage = signal.kind, context.recordsHarmonics else { return reasons }
        if signal.harmonic == nil { reasons.append("谐波没有确认") }
        if signal.instrument == "1st", (signal.harmonic ?? 1) == 1, let amplitude = signal.amplitude, RawPlotTable.isSilent(rows.map { amplitude[$0] }) {
            reasons.append("第 1 台锁相平均不到 50 μV，可能没有录到 1ω")
        }
        let others = table.signals.filter { $0.component == signal.component && $0.instrument != signal.instrument }
        let same = others.contains { other in
            guard let a = signal.amplitude, let b = other.amplitude else { return false }
            return rows.allSatisfy { !a[$0].isFinite || !b[$0].isFinite || abs(a[$0] - b[$0]) <= 0.002 * abs(a[$0]) + 1e-12 }
        }
        if same { reasons.append("两台锁相读数相同") }
        return reasons
    }

    /// Whether a sweep turns around at least once by more than a twentieth of its range.
    private static func returns(_ x: [Double]) -> Bool {
        let values = x.filter(\.isFinite)
        guard let low = values.min(), let high = values.max(), let first = values.first, let last = values.last, high > low else { return false }
        let step = 0.05 * (high - low)
        return high - max(first, last) > step || min(first, last) - low > step
    }

    private static func unique(_ reasons: [String]) -> [String] {
        var seen: Set<String> = []
        return reasons.filter { seen.insert($0).inserted }
    }

    // MARK: Drawing

    private static func payload(
        x: [Double], values: [Double], quantity: Quantity, signal: RawPlotTable.Signal, held: [Quantity: Double], basis: AmplitudeBasis?,
        context: Context, marked: Bool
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
            title: title(signal: signal, quantity: quantity, held: held, context: context, marked: marked),
            axisMapping: WorkbenchAxisMapping(xField: xLabel, yField: signal.axisLabel(unit: yUnit)), series: [series]
        )
    }

    /// Sample, device, temperature and the recorded signal; the mark comes last so that it is never cut off by a long name.
    private static func title(
        signal: RawPlotTable.Signal, quantity: Quantity, held: [Quantity: Double], context: Context, marked: Bool
    ) -> String {
        var parts = [context.sampleName]
        if let device = context.device { parts.append(device.replacingOccurrences(of: "deg", with: "°")) }
        if quantity != .temperature, let temperature = context.temperatureK ?? held[.temperature] { parts.append("\(number(temperature)) K") }
        if quantity != .field, let field = held[.field], abs(field) > 0.01 { parts.append("\(number(field)) T") }
        let isLockInColumn = signal.name.hasPrefix("sr830_")
        parts.append(isLockInColumn ? "\(signal.instrument.uppercased().replacingOccurrences(of: "_", with: "-")) \(signal.component?.rawValue.uppercased() ?? "")" : signal.name)
        if marked { parts.append(reviewMark) }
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
