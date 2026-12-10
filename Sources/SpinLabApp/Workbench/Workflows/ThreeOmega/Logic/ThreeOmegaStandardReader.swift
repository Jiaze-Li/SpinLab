import Foundation
import SpinLabDomain

// MARK: - Task 11 P5b — one 3ω field sweep read from a standard (V2) Dataset
//
// Everything is read by meaning (`SemanticColumnQuery`), never by column position or file name, so a
// CSV Dataset and an LVM Dataset of the same measurement give the same numbers. A Dataset that cannot
// be read safely throws a reason; it never gives a number that looks right and is not. A scientific doubt
// about data that can be read (current, loops) is not a refusal: it is reported and the user decides (K9).

/// What a 3ω result was computed from: the Dataset it read and the doubts the user confirms before α/β is derived.
struct ThreeOmegaStandardInput: Codable, Hashable, Sendable {
    let datasetID: String
    let revision: Int
    let sourceID: String
    let sampleUID: String
    /// The analysed harmonic n (the 1ω signal always takes part as well).
    let harmonic: Int
    /// Normalised device name (`30deg`, `device2`); nil when the Dataset names no readable device.
    let device: String?
    /// Where I_rms came from.
    let currentSource: CurrentSource
    /// Scientific doubts about this sweep that the user must confirm before α/β is derived from it.
    let concerns: [String]

    enum CurrentSource: String, Codable, Hashable, Sendable {
        /// The file's own excitation-current column (CSV).
        case fileColumn
        /// mean(V1ω_X / R_H) over the first rows of the file (LVM).
        case hallRatio
        /// The confirmed `current` condition, because the file has neither of the above.
        case condition
    }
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
        case .harmonicNeedsHigherOrder: return "the analysed harmonic must be 2 or higher (1ω always takes part)"
        case let .sameHarmonicTwice(n): return "two lock-ins record \(n)ω; none is picked"
        case .missingTemperature: return "the data has no temperature and the file carries none"
        case .missingCurrent: return "the excitation current is unknown: the file has no current column, no Hall resistance to derive it from, and no confirmed current condition"
        case let .unexpectedUnit(what): return "\(what) is not in the expected canonical unit"
        case .noUsableRows: return "no row has a finite field and voltage"
        }
    }
}

struct ThreeOmegaStandardReader {

    /// Relative difference between the file's own current and the confirmed condition that needs confirmation.
    static let currentTolerance = 0.01
    /// Rows of an LVM file averaged for I_rms (same as the V1 parser).
    static let iRmsAveragingRows = 20

    struct Reading: Sendable {
        let signals: ThreeOmegaFitUseCase.Signals
        let input: ThreeOmegaStandardInput
        let warnings: [String]
    }

    /// The harmonics with a transverse in-phase voltage in this Dataset, ascending.
    static func availableHarmonics(_ resolved: ResolvedMeasurement) -> [Int] {
        let columns = (try? resolved.matchingColumns(
            SemanticColumnQuery(quantity: .voltage, role: .transverse, component: .x)
        )) ?? []
        return Set(columns.compactMap { column -> Int? in
            if case let .order(n) = column.semantics.harmonic { return n }
            return nil
        }).sorted()
    }

    func read(_ resolved: ResolvedMeasurement, harmonic n: Int) throws -> Reading {
        guard resolved.workflowID?.lowercased() == "3w" else { throw ThreeOmegaStandardReadError.notThreeOmega }
        guard n >= 2 else { throw ThreeOmegaStandardReadError.harmonicNeedsHigherOrder }
        var warnings: [String] = []

        let available = Self.availableHarmonics(resolved)
        guard available.contains(n) else {
            throw ThreeOmegaStandardReadError.harmonicNotAvailable(requested: n, available: available)
        }
        let field = try resolved.requireUniqueColumn(SemanticColumnQuery(quantity: .externalMagneticField, role: .sweepAxis))
        guard field.canonicalUnit == .magneticField(.tesla) else { throw ThreeOmegaStandardReadError.unexpectedUnit("the field") }
        let v1 = try voltage(resolved, harmonic: 1)
        let vN = try voltage(resolved, harmonic: n)

        // The Hall resistance the instrument calculated (LVM only); otherwise V1ω / I_rms below.
        let hallQuery = SemanticColumnQuery(quantity: .rxy, role: .transverse, harmonic: .order(1))
        let hall = try resolved.matchingColumns(hallQuery).first
        if let hall, hall.canonicalUnit != .resistance(.ohm) { throw ThreeOmegaStandardReadError.unexpectedUnit("the Hall resistance") }

        // Same rows for every signal; a row missing any of them is left out (never interpolated).
        let count = min(field.values.count, v1.values.count, vN.values.count, hall?.values.count ?? Int.max)
        var rows: [Int] = []
        for i in 0..<count where field.values[i].isFinite && v1.values[i].isFinite && vN.values[i].isFinite {
            if let hall, !hall.values[i].isFinite { continue }
            rows.append(i)
        }
        guard rows.count >= 4 else { throw ThreeOmegaStandardReadError.noUsableRows }
        if rows.count < count { warnings.append("\(count - rows.count) row(s) without a value were left out") }
        let h = rows.map { field.values[$0] }
        let loops = Self.halfLoops(field: h)
        var concerns: [String] = []
        if loops > 2 { concerns.append("the field is swept through \(loops) half-loops; all points are fitted as one loop") }

        let conditionCurrentA = Self.conditionCurrentRmsAmpere(resolved)
        let (iRms, source, currentConcern) = try current(resolved, v1: rows.map { v1.values[$0] }, hall: hall.map { column in rows.map { column.values[$0] } },
                                                  conditionRmsA: conditionCurrentA)
        let v1Rows = rows.map { v1.values[$0] }
        let rHall = hall.map { column in rows.map { column.values[$0] } } ?? v1Rows.map { $0 / iRms }

        if let currentConcern { concerns.append(currentConcern) }
        warnings.append(contentsOf: concerns)

        let temperature = try Self.temperature(resolved)
        let deviceText = resolved.conditions["device"] ?? resolved.conditions["Device"]
        let key = deviceText.flatMap { SampleDeviceKey(conditionText: $0) }

        let signals = ThreeOmegaFitUseCase.Signals(
            temperatureK: temperature, device: key?.canonical ?? (deviceText ?? ""),
            field: h, v1: v1Rows, vN: rows.map { vN.values[$0] }, rHall: rHall, iRms: iRms
        )
        return Reading(
            signals: signals,
            input: ThreeOmegaStandardInput(
                datasetID: resolved.identity.datasetID, revision: resolved.identity.revision,
                sourceID: resolved.identity.sourceID, sampleUID: resolved.identity.sampleUID,
                harmonic: n, device: key?.canonical, currentSource: source, concerns: concerns
            ),
            warnings: warnings
        )
    }

    // MARK: Columns

    private func voltage(_ resolved: ResolvedMeasurement, harmonic n: Int) throws -> ResolvedSemanticColumn {
        let query = SemanticColumnQuery(quantity: .voltage, role: .transverse, harmonic: .order(n), component: .x)
        let matches = try resolved.matchingColumns(query)
        guard let first = matches.first else {
            throw ThreeOmegaStandardReadError.harmonicNotAvailable(requested: n, available: Self.availableHarmonics(resolved))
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
        if let text = resolved.conditions["temperature"] {
            let digits = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "K", with: "").trimmingCharacters(in: .whitespaces)
            if let value = Double(digits), value.isFinite { return value }
        }
        throw ThreeOmegaStandardReadError.missingTemperature
    }

    // MARK: Current

    /// The confirmed `current` condition (milliampere) as an rms value in ampere, using its saved amplitude convention.
    static func conditionCurrentRmsAmpere(_ resolved: ResolvedMeasurement) -> Double? {
        guard let text = resolved.conditions["current"], let mA = Double(text.trimmingCharacters(in: .whitespaces)),
              mA.isFinite, mA > 0 else { return nil }
        switch resolved.conditionAmplitudeBasis("current") {
        case .peak?: return mA * 1e-3 / 2.0.squareRoot()
        case .rms?, .dc?: return mA * 1e-3
        case nil: return nil
        }
    }

    private func current(
        _ resolved: ResolvedMeasurement, v1: [Double], hall: [Double]?, conditionRmsA: Double?
    ) throws -> (iRms: Double, source: ThreeOmegaStandardInput.CurrentSource, concern: String?) {
        let conditionPresent = resolved.conditions["current"] != nil
        let query = SemanticColumnQuery(quantity: .current, role: .excitation)
        if let column = try resolved.matchingColumns(query).first {
            guard column.canonicalUnit == .current(.milliampere) else { throw ThreeOmegaStandardReadError.unexpectedUnit("the excitation current") }
            let finite = column.values.filter { $0.isFinite && $0 > 0 }
            guard !finite.isEmpty else { throw ThreeOmegaStandardReadError.missingCurrent }
            let mA = finite.reduce(0, +) / Double(finite.count)
            let rms = column.semantics.amplitudeBasis == .peak ? mA * 1e-3 / 2.0.squareRoot() : mA * 1e-3
            return (rms, .fileColumn, Self.mismatch(fileRmsA: rms, conditionRmsA: conditionRmsA, conditionPresent: conditionPresent))
        }
        if let hall {
            var sum = 0.0, used = 0
            for i in 0..<v1.count where used < Self.iRmsAveragingRows && hall[i] != 0 {
                sum += v1[i] / hall[i]
                used += 1
            }
            if used > 0 {
                let fromFile = sum / Double(used)
                guard fromFile.isFinite, fromFile > 0 else { throw ThreeOmegaStandardReadError.missingCurrent }
                let concern = conditionRmsA == nil
                    ? "the file's own current could not be checked against a confirmed current condition; α/β uses the file's current"
                    : Self.mismatch(fileRmsA: fromFile, conditionRmsA: conditionRmsA)
                return (fromFile, .hallRatio, concern)
            }
        }
        if let conditionRmsA { return (conditionRmsA, .condition, nil) }
        throw ThreeOmegaStandardReadError.missingCurrent
    }

    /// The doubt when the file's current and the confirmed current condition disagree by more than 1%.
    private static func mismatch(fileRmsA: Double, conditionRmsA: Double?, conditionPresent: Bool = false) -> String? {
        guard let conditionRmsA else {
            return conditionPresent ? "the confirmed current condition has no amplitude convention (peak or rms), so the file's current cannot be checked against it; α/β uses the file's current" : nil
        }
        let relative = abs(fileRmsA - conditionRmsA) / conditionRmsA
        guard relative > currentTolerance else { return nil }
        return String(
            format: "the current in the file (%.4g mA rms) differs from the confirmed current condition (%.4g mA rms) by %.1f%%; α/β uses the file's current",
            fileRmsA * 1e3, conditionRmsA * 1e3, relative * 100
        )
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
