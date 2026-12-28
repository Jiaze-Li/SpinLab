import Foundation
import SpinLabDomain

// MARK: - Task 11 P5b — one 3ω field sweep read from a standard (V2) Dataset
//
// Everything is read by meaning (`SemanticColumnQuery`), never by column position or file name, so a
// CSV Dataset and an LVM Dataset of the same measurement give the same numbers. A Dataset that cannot
// be read safely throws a reason; it never gives a number that looks right and is not. A scientific doubt
// about data that can be read (loops) is not a refusal: it is reported and the user decides (K9).
// The confirmed workflow name is not looked at: the columns decide what can be read (#644).

/// What a 3ω result was computed from: the Dataset it read and the doubts the user confirms before α/β is derived.
struct ThreeOmegaStandardInput: Codable, Hashable, Sendable {
    let datasetID: String
    let revision: Int
    let sourceID: String
    let sampleUID: String
    /// The analysed harmonic n (the 1ω signal takes part as well when the Dataset records it).
    let harmonic: Int
    /// Normalised device name (`30deg`, `device2`); nil when the Dataset names no readable device.
    let device: String?
    /// Scientific doubts about this sweep that the user must confirm before α/β is derived from it.
    let concerns: [String]
}

enum ThreeOmegaStandardReadError: LocalizedError, Equatable {
    case harmonicNotAvailable(requested: Int, available: [Int])
    case harmonicNeedsHigherOrder
    case sameHarmonicTwice(Int)
    case duplicateColumn(String)
    case missingTemperature
    case missingCurrent
    case unexpectedUnit(String)
    case noUsableRows

    var errorDescription: String? {
        switch self {
        case let .harmonicNotAvailable(requested, available):
            let have = available.isEmpty ? "none" : available.map { "\($0)ω" }.joined(separator: ", ")
            return "the data has no \(SignalComponent.signalName(harmonic: requested)) signal (it has: \(have))"
        case .harmonicNeedsHigherOrder: return "the analysed harmonic must be 2 or higher (1ω takes part whenever the data records it)"
        case let .sameHarmonicTwice(n): return "two lock-ins record \(n)ω; none is picked"
        case let .duplicateColumn(name): return "the Dataset has more than one \(name) column"
        case .missingTemperature: return "the data has no temperature and the file carries none"
        case .missingCurrent: return "the data has no excitation current; standardize the file again with the current mapping rules"
        case let .unexpectedUnit(what): return "\(what) is not in the expected canonical unit"
        case .noUsableRows: return "no row has a finite field and voltage"
        }
    }
}

struct ThreeOmegaStandardReader {

    struct Reading: Sendable {
        let signals: ThreeOmegaFitUseCase.Signals
        let input: ThreeOmegaStandardInput
        let temperatureEvidence: TemperatureEvidence
        /// Zero-based indices in this standardized Dataset, before the harmonic-specific finite-row filter.
        let omittedRows: [Int]
        let warnings: [String]
        /// The analysed harmonic's phase check, and the 1ω control's (nil without a 1ω signal; stated only, never a warning).
        let phase: ThreeOmegaPhaseCheck
        let controlPhase: ThreeOmegaPhaseCheck?
        /// Whether the 1ω Hall resistance is the one the instrument calculated, not V1ω X / I_rms.
        var hallFromInstrument = false
    }

    static let fieldQuery = SemanticColumnQuery(quantity: .externalMagneticField, role: .sweepAxis)
    static let voltageQuery = SemanticColumnQuery(quantity: .voltage, role: .transverse)

    /// The harmonics whose transverse signal (`SignalComponent.carrying(harmonic:)`) is in this Dataset, ascending. A table whose
    /// columns cannot be looked up throws: that is a read failure, not a Dataset without harmonics.
    static func availableHarmonics(_ resolved: ResolvedMeasurement) throws -> [Int] {
        let columns = try [SignalComponent.x, .y].flatMap { component in
            try resolved.matchingColumns(SemanticColumnQuery(quantity: .voltage, role: .transverse, component: component))
        }
        return Set(columns.compactMap { column -> Int? in
            guard case let .order(n) = column.semantics.harmonic, column.semantics.component == .carrying(harmonic: n) else { return nil }
            return n
        }).sorted()
    }

    func read(_ resolved: ResolvedMeasurement, harmonic n: Int) throws -> Reading {
        guard n >= 2 else { throw ThreeOmegaStandardReadError.harmonicNeedsHigherOrder }
        var warnings: [String] = []

        let available = try Self.availableHarmonics(resolved)
        guard available.contains(n) else {
            throw ThreeOmegaStandardReadError.harmonicNotAvailable(requested: n, available: available)
        }
        let field = try resolved.requireUniqueColumn(Self.fieldQuery)
        guard field.canonicalUnit == .magneticField(.tesla) else { throw ThreeOmegaStandardReadError.unexpectedUnit("the field") }
        // A file that recorded only the analysed harmonic (one lock-in) has no 1ω: every 1ω result is then
        // missing, never estimated, and the nω curve is still read.
        let v1 = available.contains(1) ? try voltage(resolved, harmonic: 1) : nil
        let vN = try voltage(resolved, harmonic: n)
        if v1 == nil { warnings.append(Self.noFirstHarmonicNote) }

        // The Hall resistance the instrument calculated (LVM only); otherwise V1ω / I_rms below.
        let hallQuery = SemanticColumnQuery(quantity: .rxy, role: .transverse, harmonic: .order(1))
        let hallMatches = try resolved.matchingColumns(hallQuery)
        guard hallMatches.count <= 1 else { throw ThreeOmegaStandardReadError.duplicateColumn("1ω Hall resistance") }
        let hall = hallMatches.first
        if let hall, hall.canonicalUnit != .resistance(.ohm) { throw ThreeOmegaStandardReadError.unexpectedUnit("the Hall resistance") }

        // Same rows for every signal; a row missing any of them is left out (never interpolated).
        let count = min(field.values.count, v1?.values.count ?? Int.max, vN.values.count, hall?.values.count ?? Int.max)
        var rows: [Int] = []
        var omittedRows: [Int] = []
        for i in field.values.indices {
            guard i < count, field.values[i].isFinite, vN.values[i].isFinite,
                  v1?.values[i].isFinite != false, hall?.values[i].isFinite != false else {
                omittedRows.append(i)
                continue
            }
            rows.append(i)
        }
        guard rows.count >= 4 else { throw ThreeOmegaStandardReadError.noUsableRows }
        if !omittedRows.isEmpty { warnings.append("\(omittedRows.count) row(s) without a value were left out") }
        let h = rows.map { field.values[$0] }
        let loops = Self.halfLoops(field: h)
        var concerns: [String] = []
        if loops > 2 { concerns.append("the field is swept through \(loops) half-loops; all points are fitted as one loop") }

        let iRms = try Self.excitationRmsAmpere(resolved)
        let frequencyHz = try Self.excitationFrequencyHz(resolved)
        let v1Rows = v1.map { column in rows.map { column.values[$0] } } ?? rows.map { _ in Double.nan }
        let vNRows = rows.map { vN.values[$0] }
        let rHall = hall.map { column in rows.map { column.values[$0] } } ?? v1Rows.map { $0 / iRms }

        let phase = ThreeOmegaPhaseCheck.of(resolved, harmonic: n, rows: rows, signal: vNRows)
        if let note = Self.phaseWarning(phase, harmonic: n) { warnings.append(note) }
        warnings.append(contentsOf: concerns)

        let temperature = try Self.temperatureEvidence(resolved)
        let deviceText = TypedConditionAccessor.deviceName(conditions: resolved.conditions)
        let key = deviceText.flatMap { SampleDeviceKey(conditionText: $0) }

        let signals = ThreeOmegaFitUseCase.Signals(
            temperatureK: temperature.groupingK, device: key?.canonical ?? (deviceText ?? ""),
            field: h, v1: v1Rows, vN: vNRows, rHall: rHall, iRms: iRms, frequencyHz: frequencyHz
        )
        return Reading(
            signals: signals,
            input: ThreeOmegaStandardInput(
                datasetID: resolved.identity.datasetID, revision: resolved.identity.revision,
                sourceID: resolved.identity.sourceID, sampleUID: resolved.identity.sampleUID,
                harmonic: n, device: key?.canonical, concerns: concerns
            ),
            temperatureEvidence: temperature, omittedRows: omittedRows,
            warnings: warnings, phase: phase,
            controlPhase: v1 == nil ? nil : ThreeOmegaPhaseCheck.of(resolved, harmonic: 1, rows: rows, signal: v1Rows), hallFromInstrument: hall != nil
        )
    }

    /// Why a sweep read from a 3ω-only Dataset shows no 1ω result.
    static let noFirstHarmonicNote =
        "the data has no 1ω signal, so R(1ω), R_AHE(1ω), Hc(1ω) and α/β are not computed for this sweep"

    // MARK: Columns

    private func voltage(_ resolved: ResolvedMeasurement, harmonic n: Int) throws -> ResolvedSemanticColumn {
        let query = SemanticColumnQuery(quantity: .voltage, role: .transverse, harmonic: .order(n), component: .carrying(harmonic: n))
        let matches = try resolved.matchingColumns(query)
        guard let first = matches.first else {
            throw ThreeOmegaStandardReadError.harmonicNotAvailable(requested: n, available: (try? Self.availableHarmonics(resolved)) ?? [])
        }
        guard matches.count == 1 else { throw ThreeOmegaStandardReadError.sameHarmonicTwice(n) }
        guard first.canonicalUnit == .voltage(.volt) else { throw ThreeOmegaStandardReadError.unexpectedUnit("the \(n)ω voltage") }
        return first
    }

    /// Temperature used for grouping and the thermometer readings of the entire Dataset, before row filtering.
    struct TemperatureEvidence: Codable, Equatable, Sendable {
        enum Source: String, Codable, Sendable { case setpoint, measured, instrumentComputed, condition }
        struct Summary: Codable, Equatable, Sendable {
            let meanK: Double
            let minK: Double
            let maxK: Double
            let points: Int
            let sourceColumnIndex: Int

            init?(_ column: ResolvedSemanticColumn) {
                guard column.canonicalUnit == .temperature(.kelvin) else { return nil }
                let values = column.values.filter(\.isFinite)
                guard let low = values.min(), let high = values.max() else { return nil }
                meanK = values.reduce(0, +) / Double(values.count)
                minK = low
                maxK = high
                points = values.count
                sourceColumnIndex = column.sourceColumnIndex
            }
        }

        let groupingK: Double
        let source: Source
        let measured: Summary?
        let measuredUnavailable: String?
    }

    static func temperature(_ resolved: ResolvedMeasurement) throws -> Double {
        try temperatureEvidence(resolved).groupingK
    }

    static func temperatureEvidence(_ resolved: ResolvedMeasurement) throws -> TemperatureEvidence {
        let columns = try resolved.matchingColumns(.init(quantity: .temperature))
        let targets = columns.filter { $0.semantics.valueOrigin == .setpoint }
        guard targets.count <= 1 else { throw ThreeOmegaStandardReadError.duplicateColumn("setpoint temperature") }
        let readings = columns.filter { $0.semantics.valueOrigin == .measured }
        let measured = readings.count == 1 ? TemperatureEvidence.Summary(readings[0]) : nil
        func evidence(_ value: Double, _ source: TemperatureEvidence.Source) -> TemperatureEvidence {
            let reason = readings.isEmpty ? "no measured temperature column"
                : readings.count > 1 ? "multiple measured temperature columns" : "no finite measured temperature in kelvin"
            return .init(groupingK: value, source: source, measured: measured, measuredUnavailable: measured == nil ? reason : nil)
        }
        // Preserve the existing grouping priority and its refusal of ambiguous fallback columns.
        if let target = targets.first, let summary = TemperatureEvidence.Summary(target) {
            return evidence(summary.meanK, .setpoint)
        }
        guard columns.count <= 1 else { throw ThreeOmegaStandardReadError.duplicateColumn("temperature") }
        if let measured { return evidence(measured.meanK, .measured) }
        if let column = columns.first, let summary = TemperatureEvidence.Summary(column) {
            return evidence(summary.meanK, .instrumentComputed)
        }
        if let value = TypedConditionAccessor.temperatureK(conditions: resolved.conditions), value.isFinite {
            return evidence(value, .condition)
        }
        throw ThreeOmegaStandardReadError.missingTemperature
    }

    // MARK: Current

    /// I_rms from the Dataset's excitation-current column, which every 3ω source format provides.
    static func excitationRmsAmpere(_ resolved: ResolvedMeasurement) throws -> Double {
        let matches = try resolved.matchingColumns(SemanticColumnQuery(quantity: .current, role: .excitation))
        guard matches.count <= 1 else { throw ThreeOmegaStandardReadError.duplicateColumn("excitation current") }
        guard let column = matches.first else {
            throw ThreeOmegaStandardReadError.missingCurrent
        }
        guard column.canonicalUnit == .current(.milliampere) else { throw ThreeOmegaStandardReadError.unexpectedUnit("the excitation current") }
        let finite = column.values.filter { $0.isFinite && $0 > 0 }
        guard !finite.isEmpty else { throw ThreeOmegaStandardReadError.missingCurrent }
        let mA = finite.reduce(0, +) / Double(finite.count)
        return column.semantics.amplitudeBasis == .peak ? mA * 1e-3 / 2.0.squareRoot() : mA * 1e-3
    }

    /// Excitation frequency in Hz when the Dataset records a unique frequency column.
    static func excitationFrequencyHz(_ resolved: ResolvedMeasurement) throws -> Double? {
        let matches = try resolved.matchingColumns(SemanticColumnQuery(quantity: .frequency))
        guard matches.count <= 1 else { throw ThreeOmegaStandardReadError.duplicateColumn("excitation frequency") }
        guard let column = matches.first else { return nil }
        let finite = column.values.filter { $0.isFinite && $0 > 0 }
        guard !finite.isEmpty else { return nil }
        let meanValue = finite.reduce(0, +) / Double(finite.count)
        switch column.canonicalUnit {
        case .frequency(.hertz): return meanValue
        case .frequency(.kilohertz): return meanValue * 1000
        default: throw ThreeOmegaStandardReadError.unexpectedUnit("the excitation frequency")
        }
    }

    /// What marks a reader warning as the phase diagnostic.
    static let phaseDiagnosticMark = "phase diagnostic only"

    /// The warning for a noticeable swing in the component that does not carry the signal.
    private static func phaseWarning(_ check: ThreeOmegaPhaseCheck, harmonic n: Int) -> String? {
        guard check.state == .aboveThreshold else { return nil }
        let (name, fitted) = check.component == "X" ? ("in-phase X", "quadrature Y") : ("quadrature Y", "in-phase X")
        return "\(n)ω \(name) has a noticeable swing relative to \(check.component == "X" ? "Y" : "X") (\(phaseDiagnosticMark); only \(fitted) is fitted)"
    }

    // MARK: Loops

    /// Number of swings of the field between its two outer bands (|H| ≥ half of the largest). A single
    /// +→−→+ (or −→+→−) loop has two; chatter near zero or inside a band does not count.
    static func halfLoops(field: [Double]) -> Int {
        guard let hMax = field.map({ abs($0) }).max(), hMax > 0 else { return 0 }
        let band = 0.5 * hMax
        var last = 0
        var swings = 0
        for value in field {
            let side = value >= band ? 1 : (value <= -band ? -1 : 0)
            guard side != 0 else { continue }
            if last != 0, side != last { swings += 1 }
            last = side
        }
        return swings
    }
}
