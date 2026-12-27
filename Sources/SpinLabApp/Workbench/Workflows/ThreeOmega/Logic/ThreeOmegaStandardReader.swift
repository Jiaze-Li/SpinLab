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
        let warnings: [String]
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
        for i in 0..<count where field.values[i].isFinite && vN.values[i].isFinite {
            if let v1, !v1.values[i].isFinite { continue }
            if let hall, !hall.values[i].isFinite { continue }
            rows.append(i)
        }
        guard rows.count >= 4 else { throw ThreeOmegaStandardReadError.noUsableRows }
        if rows.count < count { warnings.append("\(count - rows.count) row(s) without a value were left out") }
        let h = rows.map { field.values[$0] }
        let loops = Self.halfLoops(field: h)
        var concerns: [String] = []
        if loops > 2 { concerns.append("the field is swept through \(loops) half-loops; all points are fitted as one loop") }

        let iRms = try Self.excitationRmsAmpere(resolved)
        let frequencyHz = try Self.excitationFrequencyHz(resolved)
        let v1Rows = v1.map { column in rows.map { column.values[$0] } } ?? rows.map { _ in Double.nan }
        let vNRows = rows.map { vN.values[$0] }
        let rHall = hall.map { column in rows.map { column.values[$0] } } ?? v1Rows.map { $0 / iRms }

        if let phaseNote = Self.phaseDiagnostic(resolved, harmonic: n, rows: rows, signal: vNRows) {
            warnings.append(phaseNote)
        }
        warnings.append(contentsOf: concerns)

        let temperature = try Self.temperature(resolved)
        let deviceText = TypedConditionAccessor.deviceName(conditions: resolved.conditions)
        let key = deviceText.flatMap { SampleDeviceKey(conditionText: $0) }

        let signals = ThreeOmegaFitUseCase.Signals(
            temperatureK: temperature, device: key?.canonical ?? (deviceText ?? ""),
            field: h, v1: v1Rows, vN: vNRows, rHall: rHall, iRms: iRms, frequencyHz: frequencyHz
        )
        return Reading(
            signals: signals,
            input: ThreeOmegaStandardInput(
                datasetID: resolved.identity.datasetID, revision: resolved.identity.revision,
                sourceID: resolved.identity.sourceID, sampleUID: resolved.identity.sampleUID,
                harmonic: n, device: key?.canonical, concerns: concerns
            ),
            warnings: warnings, hallFromInstrument: hall != nil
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

    /// Setpoint temperature of the (constant) Dataset, else a unique temperature column, else the confirmed condition.
    /// Coexisting setpoint and measured temperature columns are allowed: setpoint takes precedence.
    static func temperature(_ resolved: ResolvedMeasurement) throws -> Double {
        let setpoints = try resolved.matchingColumns(SemanticColumnQuery(quantity: .temperature, valueOrigin: .setpoint))
        guard setpoints.count <= 1 else { throw ThreeOmegaStandardReadError.duplicateColumn("setpoint temperature") }
        if let column = setpoints.first, column.canonicalUnit == .temperature(.kelvin) {
            let finite = column.values.filter(\.isFinite)
            if !finite.isEmpty { return finite.reduce(0, +) / Double(finite.count) }
        }
        let temperatures = try resolved.matchingColumns(SemanticColumnQuery(quantity: .temperature, valueOrigin: nil))
        guard temperatures.count <= 1 else { throw ThreeOmegaStandardReadError.duplicateColumn("temperature") }
        if let column = temperatures.first, column.canonicalUnit == .temperature(.kelvin) {
            let finite = column.values.filter(\.isFinite)
            if !finite.isEmpty { return finite.reduce(0, +) / Double(finite.count) }
        }
        if let value = TypedConditionAccessor.temperatureK(conditions: resolved.conditions), value.isFinite {
            return value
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

    /// A noticeable swing in the component that does not carry the signal. A partly recorded column still informs it.
    private static func phaseDiagnostic(_ resolved: ResolvedMeasurement, harmonic n: Int, rows: [Int], signal: [Double]) -> String? {
        let signalIsY = SignalComponent.carrying(harmonic: n) == .y
        let query = SemanticColumnQuery(quantity: .voltage, role: .transverse, harmonic: .order(n), component: signalIsY ? .x : .y)
        guard let matches = try? resolved.matchingColumns(query), matches.count == 1,
              let column = matches.first, column.canonicalUnit == .voltage(.volt) else { return nil }
        let other = rows.compactMap { $0 < column.values.count ? column.values[$0] : nil }.filter(\.isFinite)
        guard let low = other.min(), let high = other.max(),
              let signalLow = signal.min(), let signalHigh = signal.max() else { return nil }
        let span = high - low
        guard span > 1e-12, span >= 0.5 * (signalHigh - signalLow) else { return nil }
        let (name, fitted) = signalIsY ? ("in-phase X", "quadrature Y") : ("quadrature Y", "in-phase X")
        return "\(n)ω \(name) has a noticeable swing relative to \(signalIsY ? "Y" : "X") (\(phaseDiagnosticMark); only \(fitted) is fitted)"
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
