import Foundation
import SpinLabDomain

// MARK: - Task 11 P5b — one 3ω field sweep read from a standard (V2) Dataset
//
// Everything is read by meaning (`SemanticColumnQuery`), never by column position or file name, so a
// CSV Dataset and an LVM Dataset of the same measurement give the same numbers. A Dataset that cannot
// be read safely throws a reason; it never gives a number that looks right and is not. A scientific doubt
// about data that can be read (loops) is not a refusal: it is reported and the user decides (K9).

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
    case notThreeOmega
    case harmonicNotAvailable(requested: Int, available: [Int])
    case harmonicNeedsHigherOrder
    case sameHarmonicTwice(Int)
    case missingTemperature
    case missingCurrent
    case unexpectedUnit(String)
    case noUsableRows

    var errorDescription: String? {
        switch self {
        case .notThreeOmega: return "this file is not confirmed as a 3ω measurement"
        case let .harmonicNotAvailable(requested, available):
            let have = available.isEmpty ? "none" : available.map { "\($0)ω" }.joined(separator: ", ")
            return "the data has no \(requested)ω signal (it has: \(have))"
        case .harmonicNeedsHigherOrder: return "the analysed harmonic must be 2 or higher (1ω takes part whenever the data records it)"
        case let .sameHarmonicTwice(n): return "two lock-ins record \(n)ω; none is picked"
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
        var quadratureVolts: [Double]? = nil
    }

    /// The harmonics with a transverse in-phase voltage in this Dataset, ascending. A table whose columns
    /// cannot be looked up throws: that is a read failure, not a Dataset without harmonics.
    static func availableHarmonics(_ resolved: ResolvedMeasurement) throws -> [Int] {
        let columns = try resolved.matchingColumns(SemanticColumnQuery(quantity: .voltage, role: .transverse, component: .x))
        return Set(columns.compactMap { column -> Int? in
            if case let .order(n) = column.semantics.harmonic { return n }
            return nil
        }).sorted()
    }

    func read(_ resolved: ResolvedMeasurement, harmonic n: Int) throws -> Reading {
        guard resolved.workflowID?.lowercased() == "3w" else { throw ThreeOmegaStandardReadError.notThreeOmega }
        guard n >= 2 else { throw ThreeOmegaStandardReadError.harmonicNeedsHigherOrder }
        var warnings: [String] = []

        let available = try Self.availableHarmonics(resolved)
        guard available.contains(n) else {
            throw ThreeOmegaStandardReadError.harmonicNotAvailable(requested: n, available: available)
        }
        let field = try resolved.requireUniqueColumn(SemanticColumnQuery(quantity: .externalMagneticField, role: .sweepAxis))
        guard field.canonicalUnit == .magneticField(.tesla) else { throw ThreeOmegaStandardReadError.unexpectedUnit("the field") }
        // A file that recorded only the analysed harmonic (one lock-in) has no 1ω: every 1ω result is then
        // missing, never estimated, and the nω curve is still read.
        let v1 = available.contains(1) ? try voltage(resolved, harmonic: 1) : nil
        let vN = try voltage(resolved, harmonic: n)
        if v1 == nil { warnings.append(Self.noFirstHarmonicNote) }

        // The Hall resistance the instrument calculated (LVM only); otherwise V1ω / I_rms below.
        let hallQuery = SemanticColumnQuery(quantity: .rxy, role: .transverse, harmonic: .order(1))
        let hall = try resolved.matchingColumns(hallQuery).first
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
        let frequencyHz = Self.excitationFrequencyHz(resolved)
        let v1Rows = v1.map { column in rows.map { column.values[$0] } } ?? rows.map { _ in Double.nan }
        let vNRows = rows.map { vN.values[$0] }
        let rHall = hall.map { column in rows.map { column.values[$0] } } ?? v1Rows.map { $0 / iRms }

        let quadrature = Self.quadrature(resolved, harmonic: n, rows: rows)
        if let phaseNote = Self.quadraturePhaseDiagnostic(quadrature, harmonic: n, xValues: vNRows) {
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
            warnings: warnings,
            quadratureVolts: quadrature.count == h.count ? quadrature : nil
        )
    }

    /// Why a sweep read from a 3ω-only Dataset shows no 1ω result.
    static let noFirstHarmonicNote =
        "the data has no 1ω signal, so R(1ω), R_AHE(1ω), Hc(1ω) and α/β are not computed for this sweep"

    // MARK: Columns

    private func voltage(_ resolved: ResolvedMeasurement, harmonic n: Int) throws -> ResolvedSemanticColumn {
        let query = SemanticColumnQuery(quantity: .voltage, role: .transverse, harmonic: .order(n), component: .x)
        let matches = try resolved.matchingColumns(query)
        guard let first = matches.first else {
            throw ThreeOmegaStandardReadError.harmonicNotAvailable(requested: n, available: (try? Self.availableHarmonics(resolved)) ?? [])
        }
        guard matches.count == 1 else { throw ThreeOmegaStandardReadError.sameHarmonicTwice(n) }
        guard first.canonicalUnit == .voltage(.volt) else { throw ThreeOmegaStandardReadError.unexpectedUnit("the \(n)ω voltage") }
        return first
    }

    /// Setpoint temperature of the (constant) Dataset, else any temperature column, else the confirmed condition.
    private static func temperature(_ resolved: ResolvedMeasurement) throws -> Double {
        for origin in [SignalValueOrigin.setpoint, nil] {
            let query = SemanticColumnQuery(quantity: .temperature, valueOrigin: origin)
            if let column = try resolved.matchingColumns(query).first, column.canonicalUnit == .temperature(.kelvin) {
                let finite = column.values.filter(\.isFinite)
                if !finite.isEmpty { return finite.reduce(0, +) / Double(finite.count) }
            }
        }
        if let value = TypedConditionAccessor.temperatureK(conditions: resolved.conditions), value.isFinite {
            return value
        }
        throw ThreeOmegaStandardReadError.missingTemperature
    }

    // MARK: Current

    /// I_rms from the Dataset's excitation-current column, which every 3ω source format provides.
    private static func excitationRmsAmpere(_ resolved: ResolvedMeasurement) throws -> Double {
        guard let column = try resolved.matchingColumns(SemanticColumnQuery(quantity: .current, role: .excitation)).first else {
            throw ThreeOmegaStandardReadError.missingCurrent
        }
        guard column.canonicalUnit == .current(.milliampere) else { throw ThreeOmegaStandardReadError.unexpectedUnit("the excitation current") }
        let finite = column.values.filter { $0.isFinite && $0 > 0 }
        guard !finite.isEmpty else { throw ThreeOmegaStandardReadError.missingCurrent }
        let mA = finite.reduce(0, +) / Double(finite.count)
        return column.semantics.amplitudeBasis == .peak ? mA * 1e-3 / 2.0.squareRoot() : mA * 1e-3
    }

    /// Excitation frequency in Hz when the Dataset records a frequency column.
    private static func excitationFrequencyHz(_ resolved: ResolvedMeasurement) -> Double? {
        guard let column = try? resolved.matchingColumns(SemanticColumnQuery(quantity: .frequency)).first else { return nil }
        let finite = column.values.filter { $0.isFinite && $0 > 0 }
        guard !finite.isEmpty else { return nil }
        let meanValue = finite.reduce(0, +) / Double(finite.count)
        switch column.canonicalUnit {
        case .frequency(.hertz): return meanValue
        case .frequency(.kilohertz): return meanValue * 1000
        default: return nil
        }
    }

    // A partial Y column can still inform the existing diagnostic, but cannot be paired with the full field axis.
    private static func quadrature(_ resolved: ResolvedMeasurement, harmonic n: Int, rows: [Int]) -> [Double] {
        let query = SemanticColumnQuery(quantity: .voltage, role: .transverse, harmonic: .order(n), component: .y)
        guard let matches = try? resolved.matchingColumns(query), matches.count == 1,
              let yCol = matches.first, yCol.canonicalUnit == .voltage(.volt) else { return [] }
        return rows.compactMap { $0 < yCol.values.count ? yCol.values[$0] : nil }.filter(\.isFinite)
    }

    private static func quadraturePhaseDiagnostic(_ yValues: [Double], harmonic n: Int, xValues: [Double]) -> String? {
        guard let yLo = yValues.min(), let yHi = yValues.max(),
              let xLo = xValues.min(), let xHi = xValues.max() else { return nil }
        let ySpan = yHi - yLo
        let xSpan = xHi - xLo
        guard ySpan > 1e-12, ySpan >= 0.5 * xSpan else { return nil }
        return "\(n)ω quadrature Y has a noticeable swing relative to X (phase diagnostic only; only in-phase X is fitted)"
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
