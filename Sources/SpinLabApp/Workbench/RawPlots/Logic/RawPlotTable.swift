import Foundation
import SpinLabDomain

/// What a raw-value plot needs of any stored table: the quantities that may be swept or held, and the recorded signals,
/// each in the unit of `MeasurementUnitCatalog`. Columns are found by their recorded names, so a table that was never
/// mapped reads the same way as a standard Dataset.
struct RawPlotTable: Sendable {
    enum Quantity: String, CaseIterable, Sendable {
        case field, temperature, angle, current, frequency, harmonicPass

        /// How far a quantity may wander and still count as unchanged: the larger of the two.
        var tolerance: (absolute: Double, relative: Double) {
            switch self {
            case .field: return (0.006, 0.002)
            case .temperature: return (0.5, 0.01)
            case .angle: return (0.5, 0)
            case .current: return (1e-6, 0.02)
            case .frequency: return (1, 0)
            case .harmonicPass: return (0.1, 0)
            }
        }
    }

    struct Signal: Sendable {
        enum Kind: Sendable { case voltage, resistance(SignalRole?) }
        /// The recorded name, such as `2nd X`, `sr830_9_y_v` or `Bridge 2`.
        var name: String
        var kind: Kind
        var values: [Double]
        var harmonic: Int?
        /// Where the harmonic was read: `file`, `mapping` (the confirmed layout of the file) or `fileName`.
        var harmonicOrigin: String?
        var component: SignalComponent?
        /// The lock-in or bridge the signal belongs to.
        var instrument: String
        /// The recorded amplitude (R) of a lock-in, when the table has it.
        var amplitude: [Double]?
        var review: [String] = []
    }

    var rowCount: Int
    var held: [Quantity: [Double]] = [:]
    /// Quantities that may be the horizontal axis, preferred first.
    var sweepable: [Quantity]
    var signals: [Signal]
    var currentBasis: AmplitudeBasis?
    /// Remarks that apply to every plot of the table.
    var review: [String] = []

    enum ReadError: Error, LocalizedError {
        case unknownLayout(String)
        case noRows

        var errorDescription: String? {
            switch self {
            case let .unknownLayout(why): return "表头不认识：\(why)"
            case .noRows: return "没有数据行"
            }
        }
    }

    /// One column of either table form: its recorded name, canonical values and mapped meaning.
    struct Column {
        var index: Int
        var name: String
        var values: [Double]
        var unit: PhysicalQuantityUnitTag
        var semantics: MeasurementColumnSemantics?
    }

    /// - Parameter channels: the channels confirmed for the Sample; nil = unconfirmed, every bridge is read.
    init(_ table: DecodedMeasurementTable, channels: [String]?) throws {
        let format: MeasurementFileFormat, names: [String]
        let columns: [Column]
        switch table {
        case let .legacyUnmapped(loaded):
            format = loaded.format
            names = loaded.rawMetadata?.declaredColumnNames ?? []
            columns = loaded.signals.map { .init(index: $0.sourceColumnIndex, name: $0.rawLabel ?? "", values: $0.values, unit: $0.sourceUnit, semantics: nil) }
            rowCount = loaded.rowCount
        case let .standardized(dataset):
            format = dataset.loaderFormat
            names = dataset.rawMetadata?.declaredColumnNames ?? []
            columns = dataset.columns.map { .init(index: $0.sourceColumnIndex, name: $0.rawLabel ?? "", values: $0.values, unit: $0.valueUnit, semantics: $0.semantics) }
            rowCount = dataset.rowCount
        }
        guard rowCount > 0 else { throw ReadError.noRows }
        sweepable = []
        signals = []
        switch format {
        case .zurichLVM: try readLVM(columns, declared: names)
        case .ppmsDAT: try readPPMS(columns, channels: channels)
        case .delimitedText: try readLockInCSV(columns)
        default: throw ReadError.unknownLayout(format.rawValue)
        }
        currentBasis = columns.first { $0.semantics?.quantity == .current }?.semantics?.amplitudeBasis
    }

    /// Values in the canonical unit; `declared` is the unit the recorded name states when the table itself has none.
    private static func canonical(_ column: Column, declared: PhysicalQuantityUnitTag) -> [Double] {
        let typed = MeasurementUnitCatalog.family(of: column.unit) == .untyped ? declared : column.unit
        return MeasurementUnitCatalog.canonicalValues(column.values, from: typed) ?? column.values
    }

    private static func harmonic(_ column: Column) -> Int? {
        if case let .order(n)? = column.semantics?.harmonic { return n }
        return nil
    }

    /// Lock-in signals whose harmonic neither the file nor a mapping states take the one the file name says
    /// marked as not confirmed. `…_2w_…`: both lock-ins read the second harmonic. `…_3w_…`: the first reads 1ω and the
    /// second 3ω; a first lock-in without a signal stays unknown, because its 1ω was not recorded.
    mutating func nameHarmonic(fromFileName name: String) {
        let words = name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard let word = ["2w", "3w"].first(where: { words.contains(Substring($0)) }) else { return }
        for index in signals.indices where signals[index].harmonic == nil {
            guard case .voltage = signals[index].kind else { continue }
            let harmonic: Int
            switch (word, signals[index].instrument) {
            case ("2w", _): harmonic = 2
            case (_, "2nd"): harmonic = 3
            case (_, "1st") where !Self.isSilent(signals[index].amplitude ?? []): harmonic = 1
            default: continue
            }
            signals[index].harmonic = harmonic
            signals[index].harmonicOrigin = "fileName"
            signals[index].review.append("谐波是按文件名里的 \(word) 标的，还没确认")
        }
    }

    /// Whether the first lock-in stayed under 50 μV on average: too little for a 1ω that was really connected.
    static func isSilent(_ amplitude: [Double]) -> Bool {
        let recorded = amplitude.map(abs).filter(\.isFinite)
        return !recorded.isEmpty && recorded.reduce(0, +) / Double(recorded.count) < 5e-5
    }

    // MARK: Lock-in text files (.lvm)

    private static let lvmNames = [
        "1st X", "1st Y", "1st R", "1st Theta", "2nd X", "2nd Y", "2nd R", "2nd Theta", "1st R_H", "Frequency_after",
    ]
    private static let lvmAxes: [String: (Quantity, PhysicalQuantityUnitTag)] = [
        "field": (.field, .magneticField(.oersted)), "temp": (.temperature, .temperature(.kelvin)),
        "current": (.current, .current(.ampere)), "position": (.angle, .angle(.degree)),
    ]

    private mutating func readLVM(_ all: [Column], declared: [String]) throws {
        let columns = Dictionary(all.filter { $0.semantics?.role != .excitation }.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
        let axisName = declared.first ?? ""
        let word = String(axisName.prefix { $0.isLetter }).lowercased()
        guard let axisColumn = columns[0], let (axis, unit) = Self.lvmAxes[word] else {
            throw ReadError.unknownLayout(axisName.isEmpty ? "第一列没有名字" : "第一列是 \(axisName)")
        }
        held[axis] = Self.canonical(axisColumn, declared: unit)
        sweepable = [axis]
        if let frequency = columns[10] { held[.frequency] = Self.canonical(frequency, declared: .frequency(.hertz)) }

        let width = (columns.keys.max() ?? 0) + 1
        // A second set of the same columns, starting again with the swept quantity.
        for (set, start) in [0, 11].enumerated() where width >= start + 9 {
            for (offset, name) in Self.lvmNames.enumerated() where name.hasSuffix(" X") || name.hasSuffix(" Y") {
                guard let column = columns[start + offset + 1] else { continue }
                let instrument = String(name.prefix(3))
                let amplitude = columns[start + (instrument == "1st" ? 3 : 7)]
                var signal = Signal(
                    name: set == 0 ? name : "\(name) (set 2)", kind: .voltage,
                    values: Self.canonical(column, declared: .voltage(.volt)), harmonic: Self.harmonic(column),
                    harmonicOrigin: Self.harmonic(column) == nil ? nil : "mapping", component: name.hasSuffix("X") ? .x : .y, instrument: set == 0 ? instrument : "\(instrument) (set 2)",
                    amplitude: amplitude.map { Self.canonical($0, declared: .voltage(.volt)) }
                )
                if set > 0 { signal.review.append("第二组列的含义文件里没有说明") }
                signals.append(signal)
            }
        }
        if axis != .current { held[.current] = Self.current(columns) }
    }

    /// The excitation current is not written in the file; the first lock-in's X divided by its recorded resistance gives it.
    private static func current(_ columns: [Int: Column]) -> [Double]? {
        guard let voltage = columns[1], let resistance = columns[9] else { return nil }
        let v = canonical(voltage, declared: .voltage(.volt)), r = canonical(resistance, declared: .resistance(.ohm))
        let current = zip(v, r).map { $1 == 0 ? Double.nan : $0 / $1 * 1e3 }
        guard let middle = RawPlotSplitter.median(current.map(abs)), middle > 0 else { return nil }
        return current
    }

    // MARK: PPMS resistance files (.dat)

    private mutating func readPPMS(_ columns: [Column], channels confirmed: [String]?) throws {
        let isConfirmed = confirmed?.isEmpty == false
        // `file`: the whole file belongs to the Sample, so every bridge does.
        let channels = isConfirmed && confirmed?.contains(measurementFileChannelID) == false ? confirmed : nil
        func column(_ start: String) -> Column? { columns.first { $0.name.hasPrefix(start) } }
        guard let field = column("Magnetic Field"), let temperature = column("Temperature"), let position = column("Sample Position") else {
            throw ReadError.unknownLayout("缺少磁场、温度或样品角度列")
        }
        held = [
            .field: Self.canonical(field, declared: .magneticField(.oersted)),
            .temperature: Self.canonical(temperature, declared: .temperature(.kelvin)),
            .angle: Self.canonical(position, declared: .angle(.degree)),
        ]
        sweepable = [.field, .temperature, .angle]
        for bridge in 1...4 where channels.map({ $0.contains("ch\(bridge)") }) ?? true {
            // `Resistance` is what every analysis reads; `Resistivity` is the same number unless a geometry was typed in.
            let candidates = [column("Bridge \(bridge) Resistance"), column("Bridge \(bridge) Resistivity")].compactMap { $0 }
            guard let source = candidates.first(where: { $0.values.contains(where: \.isFinite) }) else { continue }
            var values = Self.canonical(source, declared: .resistance(.ohm))
            if let excitation = column("Bridge \(bridge) Excitation") {
                // The bridge gives up (open or over range) by dropping its current; the resistance of that row means nothing.
                let current = Self.canonical(excitation, declared: .current(.microampere))
                for row in values.indices where current[row].isFinite && abs(current[row]) <= 1e-3 { values[row] = .nan }
            }
            signals.append(Signal(
                name: "Bridge \(bridge)", kind: .resistance(source.semantics?.role), values: values, instrument: "ch\(bridge)",
                review: !isConfirmed ? ["样品接在哪个通道还没确认"] : []
            ))
        }
    }

    // MARK: Lock-in measurement tables (.csv)

    private mutating func readLockInCSV(_ columns: [Column]) throws {
        let byName = Dictionary(columns.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        guard let field = byName["measured_field_oe"], let temperature = byName["temperature_k"] else {
            throw ReadError.unknownLayout("缺少磁场或温度列")
        }
        held[.field] = Self.canonical(field, declared: .magneticField(.oersted))
        held[.temperature] = Self.canonical(temperature, declared: .temperature(.kelvin))
        for (name, quantity, unit) in [
            ("measured_angle_deg", Quantity.angle, PhysicalQuantityUnitTag.angle(.degree)),
            ("6221_current_rms_ma", .current, .current(.milliampere)), ("6221_frequency_hz", .frequency, .frequency(.hertz)),
        ] {
            guard let column = byName[name], column.values.contains(where: \.isFinite) else { continue }
            held[quantity] = Self.canonical(column, declared: unit)
        }
        held[.harmonicPass] = byName["harmonic_pass"]?.values
        sweepable = [.field, .temperature, .angle, .current, .frequency].filter { held[$0] != nil }
        let lockIns = columns.compactMap { column -> Int? in
            guard column.name.hasPrefix("sr830_"), column.name.hasSuffix("_x_v") else { return nil }
            return Int(column.name.dropFirst("sr830_".count).dropLast("_x_v".count))
        }.sorted()
        for lockIn in lockIns {
            let recorded = Set((byName["sr830_\(lockIn)_harmonic"]?.values ?? []).filter(\.isFinite))
            for component in [SignalComponent.x, .y] {
                let name = "sr830_\(lockIn)_\(component.rawValue)_v"
                guard let column = byName[name] else { continue }
                var signal = Signal(
                    name: name, kind: .voltage, values: Self.canonical(column, declared: .voltage(.volt)),
                    harmonic: Self.harmonic(column) ?? (recorded.count == 1 ? recorded.first.map { Int($0) } : nil),
                    harmonicOrigin: recorded.count == 1 ? "file" : Self.harmonic(column) == nil ? nil : "mapping",
                    component: component, instrument: "sr830_\(lockIn)",
                    amplitude: byName["sr830_\(lockIn)_r_v"].map { Self.canonical($0, declared: .voltage(.volt)) }
                )
                if signal.harmonic == nil { signal.review.append(recorded.isEmpty ? "文件没有记录谐波" : "谐波在文件中途变化") }
                signals.append(signal)
            }
        }
    }
}
