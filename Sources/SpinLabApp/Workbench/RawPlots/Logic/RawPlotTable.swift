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
        /// Where the harmonic was read: `file` or `mapping` (the confirmed layout of the file).
        var harmonicOrigin: String?
        var component: SignalComponent?
        /// The lock-in or bridge the signal belongs to.
        var instrument: String
        /// Raw per-row harmonic column recorded by the file (e.g., `sr830_9_harmonic`), resolved per segment.
        var recordedHarmonicColumn: [Double]? = nil
    }

    var rowCount: Int
    var held: [Quantity: [Double]] = [:]
    /// Quantities that may be the horizontal axis, preferred first.
    var sweepable: [Quantity]
    var signals: [Signal]
    var currentBasis: AmplitudeBasis?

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
        let isMapped: Bool
        switch table {
        case let .legacyUnmapped(loaded):
            format = loaded.format
            names = loaded.rawMetadata?.declaredColumnNames ?? []
            columns = loaded.signals.map { .init(index: $0.sourceColumnIndex, name: $0.rawLabel ?? "", values: $0.values, unit: $0.sourceUnit, semantics: nil) }
            rowCount = loaded.rowCount
            isMapped = false
        case let .standardized(dataset):
            format = dataset.loaderFormat
            names = dataset.rawMetadata?.declaredColumnNames ?? []
            columns = dataset.columns.map { .init(index: $0.sourceColumnIndex, name: $0.rawLabel ?? "", values: $0.values, unit: $0.valueUnit, semantics: $0.semantics) }
            rowCount = dataset.rowCount
            isMapped = true
        }
        guard rowCount > 0 else { throw ReadError.noRows }
        sweepable = []
        signals = []
        switch format {
        case .zurichLVM: try readLVM(columns, declared: names, isMapped: isMapped)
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

    // MARK: Lock-in text files (.lvm)

    private static let lvmNames = [
        "1st X", "1st Y", "1st R", "1st Theta", "2nd X", "2nd Y", "2nd R", "2nd Theta", "1st R_H", "Frequency_after",
    ]
    private static let lvmAxes: [String: (Quantity, PhysicalQuantityUnitTag)] = [
        "field": (.field, .magneticField(.oersted)), "temp": (.temperature, .temperature(.kelvin)),
        "current": (.current, .current(.ampere)), "position": (.angle, .angle(.degree)),
    ]

    private mutating func readLVM(_ all: [Column], declared: [String], isMapped: Bool) throws {
        let columns = Dictionary(all.filter { $0.semantics?.role != .excitation }.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
        let axisName = declared.first ?? ""
        let word = String(axisName.prefix { $0.isLetter }).lowercased()
        guard let axisColumn = columns[0], let (axis, unit) = Self.lvmAxes[word] else {
            throw ReadError.unknownLayout(axisName.isEmpty ? "第一列没有名字" : "第一列是 \(axisName)")
        }
        held[axis] = Self.canonical(axisColumn, declared: unit)
        sweepable = [axis]
        if let frequency = columns[10] { held[.frequency] = Self.canonical(frequency, declared: .frequency(.hertz)) }

        // Read only columns 0..10 (set 1); trailing Zurich columns (11..20) are never plotted (#950).
        for (offset, name) in Self.lvmNames.enumerated() where name.hasSuffix(" X") || name.hasSuffix(" Y") {
            guard let column = columns[offset + 1] else { continue }
            if isMapped, column.semantics?.quantity != .voltage { continue }
            let instrument = String(name.prefix(3))
            signals.append(Signal(
                name: name, kind: .voltage,
                values: Self.canonical(column, declared: .voltage(.volt)), harmonic: Self.harmonic(column),
                harmonicOrigin: Self.harmonic(column) == nil ? nil : "mapping", component: name.hasSuffix("X") ? .x : .y, instrument: instrument
            ))
        }
        if axis != .current {
            if let excitation = all.first(where: { $0.semantics?.quantity == .current && $0.semantics?.role == .excitation }) {
                let mA = Self.canonical(excitation, declared: .current(.milliampere))
                held[.current] = excitation.semantics?.amplitudeBasis == .peak ? mA.map { $0 / 2.0.squareRoot() } : mA
            } else {
                held[.current] = Self.current(columns)
            }
        }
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
            // Resistance and Resistivity are distinct physical quantities; never fall back to Resistivity.
            guard let source = column("Bridge \(bridge) Resistance"), source.values.contains(where: \.isFinite) else { continue }
            var values = Self.canonical(source, declared: .resistance(.ohm))
            if let excitation = column("Bridge \(bridge) Excitation") {
                // The bridge gives up (open or over range) by dropping its current; the resistance of that row means nothing.
                let current = Self.canonical(excitation, declared: .current(.microampere))
                for row in values.indices where current[row].isFinite && abs(current[row]) <= 1e-3 { values[row] = .nan }
            }
            signals.append(Signal(
                name: "Bridge \(bridge)", kind: .resistance(source.semantics?.role), values: values, instrument: "ch\(bridge)"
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
            let harmonicColumn = byName["sr830_\(lockIn)_harmonic"]?.values
            for component in [SignalComponent.x, .y] {
                let name = "sr830_\(lockIn)_\(component.rawValue)_v"
                guard let column = byName[name] else { continue }
                let mappedHarmonic = Self.harmonic(column)
                let signal = Signal(
                    name: name, kind: .voltage, values: Self.canonical(column, declared: .voltage(.volt)),
                    harmonic: mappedHarmonic,
                    harmonicOrigin: mappedHarmonic == nil ? nil : "mapping",
                    component: component, instrument: "sr830_\(lockIn)",
                    recordedHarmonicColumn: harmonicColumn
                )
                signals.append(signal)
            }
        }
    }
}
