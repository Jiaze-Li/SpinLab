import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// #694: reproducible property and independent reference tests using Swift Testing with a fixed
/// seed. Failures print the seed and minimal input parameters so every counterexample replays.
/// Covers:
/// 1. Unit conversion (`UnitBook` and `ResultUnitConversion`, outside #692 save/publish) with
///    independent literal answers and wrong-scale counterexamples.
/// 2. 3ω HFE invariance under varying ± intercepts, linear slope, and common-mode offset; inverse
///    current scaling at fixed voltage; and insufficient-points guard (WA never stands in for HFE).
/// 3. Standard data codec (`MeasurementTableCodec`) contract values, order, identity, missing
///    values (incl. custom NaN bit patterns), column reordering, boundary row counts, and
///    idempotent repeated normalization.
@Suite("Property and reference tests (#694)")
struct PropertyAndReferenceTests {

    private static let fixedSeed: UInt64 = 0x0694_2026_1220_0001

    /// Deterministic SplitMix64 generator so seeded runs are identical across machines and runs.
    private struct SeededRNG {
        var state: UInt64

        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func nextUnit() -> Double {
            Double(nextUInt64() >> 11) / Double(1 << 53)
        }

        mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
            range.lowerBound + (range.upperBound - range.lowerBound) * nextUnit()
        }

        mutating func nextInt(in range: ClosedRange<Int>) -> Int {
            let span = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(nextUInt64() % span)
        }

        mutating func nextBool() -> Bool {
            (nextUInt64() & 1) == 1
        }

        mutating func shuffle<T>(_ items: inout [T]) {
            guard items.count > 1 else { return }
            for i in stride(from: items.count - 1, through: 1, by: -1) {
                let j = Int(nextUInt64() % UInt64(i + 1))
                items.swapAt(i, j)
            }
        }
    }

    // MARK: - 1. Unit conversion (independent known answers + wrong-scale counterexamples)

    @Test("Unit conversion matches independent literal answers and rejects wrong scales")
    func unitConversionKnownAnswersAndWrongScaleCounterexamples() throws {
        // Independent literal reference table: (input, from, to, expectedLiteral, wrongScales)
        let cases: [(Double, String, String, Double, [Double])] = [
            (1.0, "V", "mV", 1_000.0, [1.0, 100.0, 0.001]),
            (4.0, "uV", "V", 4e-6, [4e-3, 4e-9, 4e6]),
            (2.5, "mA", "A", 0.0025, [2_500.0, 0.025, 2.5]),
            (2.5, "mA", "uA", 2_500.0, [0.0025, 250.0, 2.5]),
            (500.0, "Oe", "T", 0.05, [0.5, 5.0, 5_000_000.0]),
            (500.0, "Oe", "mT", 50.0, [0.05, 500.0, 5.0]),
            (25.0, "°C", "K", 298.15, [-248.15, 298.0, 25.0]),
            (0.0, "°C", "K", 273.15, [0.0, -273.15, 273.0]),
            (300.0, "K", "C", 26.85, [573.15, 27.0, 300.0]),
            (Double.pi, "rad", "deg", 180.0, [Double.pi, 360.0, 90.0]),
            (1.0, "Ω·m³·V⁻²", "Ω·μm³·V⁻²", 1e18, [1e6, 1e12, 1e-18]),
            (100.0, "S/m", "S/cm", 1.0, [10_000.0, 10.0, 100.0]),
        ]

        for (input, from, to, expected, wrongScales) in cases {
            let outcome = ResultUnitConversion.convert(input, from: from, to: to)
            let actual = try #require(outcome.writableValue, "Expected conversion \(from)->\(to) to succeed")
            let tol = max(1e-12, abs(expected) * 1e-12)
            #expect(abs(actual - expected) <= tol, "\(input) \(from)->\(to): got \(actual), expected \(expected)")
            for wrong in wrongScales {
                #expect(abs(actual - wrong) > max(1e-9, abs(wrong) * 1e-6),
                        "\(input) \(from)->\(to) matched wrong scale \(wrong)")
            }
        }

        // Slope conversion: 1 mV/Oe = 1e-3 V / 1e-4 T = 10 V/T (not 0.1 or 1000).
        let slope = try #require(UnitBook.convertSlope(1.0, fromX: "Oe", fromY: "mV", toX: "T", toY: "V"))
        #expect(abs(slope - 10.0) <= 1e-12)
        #expect(abs(slope - 0.1) > 1.0)

        // Dimension mismatch, non-finite inputs, and unreadable units fail closed.
        #expect(ResultUnitConversion.convert(1.0, from: "T", to: "Ω").writableValue == nil)
        #expect(ResultUnitConversion.convert(1.0, from: "deg", to: "K").writableValue == nil)
        #expect(ResultUnitConversion.convert(.nan, from: "mA", to: "A").writableValue == nil)
        #expect(ResultUnitConversion.convert(.infinity, from: "mA", to: "A").writableValue == nil)
        #expect(ResultUnitConversion.convert(1.0, from: "gauss", to: "T").writableValue == nil)
        #expect(ResultUnitConversion.convert(1.0, from: "mA", to: "unknownUnit").needsConfirmation)
        #expect(ResultUnitConversion.convert(1.0, from: "mA", to: "").needsConfirmation)
    }

    @Test("Seeded unit conversion preserves literal scaling ratio and blocks symmetric factor bugs")
    func seededUnitConversionScaling() throws {
        var rng = SeededRNG(state: Self.fixedSeed)
        let linearPairs: [(String, String, Double)] = [
            ("mA", "A", 1e-3),
            ("uV", "V", 1e-6),
            ("Oe", "T", 1e-4),
            ("mΩ", "Ω", 1e-3),
            ("MΩ", "kΩ", 1e3),
            ("kHz", "Hz", 1e3),
        ]

        for trial in 0..<40 {
            let (from, to, literalScale) = linearPairs[trial % linearPairs.count]
            let sign: Double = rng.nextBool() ? 1.0 : -1.0
            let value = sign * rng.nextDouble(in: 0.25...500.0)
            let outcome = ResultUnitConversion.convert(value, from: from, to: to)
            let actual = try #require(outcome.writableValue, "seed=\(Self.fixedSeed) trial=\(trial) \(from)->\(to)")
            let expected = value * literalScale
            #expect(abs(actual - expected) <= abs(expected) * 1e-12,
                    "seed=\(Self.fixedSeed) trial=\(trial) \(value) \(from)->\(to): got \(actual), expected \(expected)")
            // Explicit wrong-scale counterexamples (catches symmetric 10x / 0.1x / inverted bugs).
            #expect(abs(actual - value * literalScale * 10.0) > abs(expected) * 0.5)
            #expect(abs(actual - value * literalScale * 0.1) > abs(expected) * 0.5)
            #expect(abs(actual - value / literalScale) > abs(expected) * 0.5)

            // Offset-based conversion check for Celsius <-> Kelvin (not a scale).
            let tempC = rng.nextDouble(in: -270.0...500.0)
            let kelvin = try #require(ResultUnitConversion.convert(tempC, from: "°C", to: "K").writableValue)
            #expect(abs(kelvin - (tempC + 273.15)) <= 1e-10,
                    "seed=\(Self.fixedSeed) trial=\(trial) °C->K: got \(kelvin), tempC=\(tempC)")
            #expect(abs(kelvin - (tempC - 273.15)) > 100.0)
        }
    }

    // MARK: - 2. 3ω HFE invariance, inverse current scaling, and insufficient-points guard

    private var fullField: [Double] {
        let desc = (0...20).map { 1.0 - 0.1 * Double($0) }
        let asc = (1...20).map { -1.0 + 0.1 * Double($0) }
        return (desc + asc).map { ($0 * 1e9).rounded() / 1e9 }
    }

    private func syntheticLoop(
        field: [Double],
        bPlus: Double,
        bMinus: Double,
        slope: Double,
        offset: Double,
        iRms: Double
    ) -> ThreeOmegaFitUseCase.Signals {
        let descCount = field.firstIndex(of: field.min()!)! + 1
        let v3 = field.enumerated().map { i, h -> Double in
            let isDesc = i < descCount
            let up = isDesc ? (h > -0.2) : (h > 0.2)
            return (up ? bPlus : bMinus) + slope * h + offset
        }
        return .init(
            temperatureK: 100,
            device: "D1",
            field: field,
            v1: field.map { _ in 0 },
            vN: v3,
            rHall: field.map { _ in 0 },
            iRms: iRms
        )
    }

    @Test("Seeded 3ω HFE is invariant to ± intercepts, ordinary-Hall slope, and common-mode offset")
    func seededThreeOmegaHFEInvariance() throws {
        var rng = SeededRNG(state: Self.fixedSeed ^ 0xA5A5_5A5A)
        let field = fullField
        let fit = ThreeOmegaFitUseCase()

        for trial in 0..<50 {
            let bPlus = rng.nextDouble(in: -20e-6...20e-6)
            var bMinus = rng.nextDouble(in: -20e-6...20e-6)
            if abs(bPlus - bMinus) < 1e-6 { bMinus = bPlus - 4e-6 }
            let slope = rng.nextDouble(in: -5e-6...5e-6)
            let offset = rng.nextDouble(in: -50e-6...50e-6)
            let iRms = rng.nextDouble(in: 0.5e-3...10e-3)
            let expectedV = 0.5 * (bPlus - bMinus)
            let expectedR = expectedV / iRms

            let result = fit.process(signals: syntheticLoop(
                field: field, bPlus: bPlus, bMinus: bMinus, slope: slope, offset: offset, iRms: iRms
            ))
            let actualV = try #require(
                result.v3omegaFit,
                "seed=\(Self.fixedSeed) trial=\(trial) b+=\(bPlus) b-=\(bMinus) slope=\(slope) offset=\(offset)"
            )
            let actualR = try #require(
                result.rahe(harmonic: 3, method: .highField),
                "seed=\(Self.fixedSeed) trial=\(trial) iRms=\(iRms)"
            )
            #expect(abs(actualV - expectedV) <= 1e-12,
                    "seed=\(Self.fixedSeed) trial=\(trial) V_AHE mismatch: got \(actualV), expected \(expectedV)")
            #expect(abs(actualR - expectedR) <= 1e-9,
                    "seed=\(Self.fixedSeed) trial=\(trial) R_AHE mismatch: got \(actualR), expected \(expectedR)")
        }
    }

    @Test("Fixed voltage with varying positive current yields invariant V_AHE and inverse R_AHE scaling")
    func fixedVoltageInverseCurrentScaling() throws {
        var rng = SeededRNG(state: Self.fixedSeed ^ 0x55AA_33CC)
        let field = fullField
        let fit = ThreeOmegaFitUseCase()
        let baseCurrent = 2e-3
        let baseResult = fit.process(signals: syntheticLoop(
            field: field, bPlus: 6e-6, bMinus: -2e-6, slope: 0.5e-6, offset: 3e-6, iRms: baseCurrent
        ))
        let baseV = try #require(baseResult.v3omegaFit)
        let baseR = try #require(baseResult.rahe(harmonic: 3, method: .highField))
        #expect(abs(baseV - 4e-6) <= 1e-12)
        #expect(abs(baseR - 2e-3) <= 1e-9)

        for trial in 0..<20 {
            let scale = rng.nextDouble(in: 0.25...8.0)
            let current = baseCurrent * scale
            let result = fit.process(signals: syntheticLoop(
                field: field, bPlus: 6e-6, bMinus: -2e-6, slope: 0.5e-6, offset: 3e-6, iRms: current
            ))
            let actualV = try #require(result.v3omegaFit, "seed=\(Self.fixedSeed) trial=\(trial) I=\(current)")
            let actualR = try #require(result.rahe(harmonic: 3, method: .highField))
            #expect(abs(actualV - baseV) <= 1e-12,
                    "V_AHE must not depend on current: got \(actualV), base \(baseV)")
            #expect(abs(actualR - baseR / scale) <= 1e-9,
                    "R_AHE must scale inversely with current (k=\(scale)): got \(actualR), expected \(baseR / scale)")
        }
    }

    @Test("Insufficient high-field points never masquerade WA as HFE")
    func insufficientHighFieldPointsNeverUseWA() {
        let fit = ThreeOmegaFitUseCase()
        // Each sweep leaves fewer than minHighFieldPoints (3) points with |H| > 0.7 * Hmax per side.
        let sparseFields: [[Double]] = [
            [1.0, 0.5, 0.0, -0.5, -1.0, -0.5, 0.0, 0.5, 1.0],
            [1.0, 0.65, 0.2, 0.0, -0.2, -0.65, -1.0, -0.65, -0.2, 0.0, 0.2, 0.65, 1.0],
            // Strict boundary: |H| == 0.7 * Hmax is excluded, leaving fewer than 3 points per side.
            [1.0, 0.7, 0.0, -0.7, -1.0, -0.7, 0.0, 0.7, 1.0],
        ]
        for field in sparseFields {
            let result = fit.process(signals: syntheticLoop(
                field: field, bPlus: 6e-6, bMinus: -2e-6, slope: 0.5e-6, offset: 1e-6, iRms: 2e-3
            ))
            #expect(result.v3omegaFit == nil, "field=\(field) must not return HFE")
            #expect(result.rahe(harmonic: 3, method: .highField) == nil, "field=\(field) must not return HFE R_AHE")
            #expect(result.v3omegaWindow.isFinite, "WA exists on field=\(field) but must never stand in for HFE")
            let data = ThreeOmegaIngestionResult(fieldSweeps: [result], device: "D1")
            let payload = ThreeOmegaPlotComputation.manifestPayload(
                .rahe, ingestion: data, methods: .init(rahe3omega: .highField)
            )
            let rahe3 = payload?.series.first { $0.metadata["harmonic"] == "3ω" }
            #expect(rahe3 == nil, "R_AHE–T plot must omit 3ω HFE series when points are insufficient")
        }
    }

    // MARK: - 3. Standard data codec (`MeasurementTableCodec`)

    private func encodeAndDecode(_ measurement: LoadedMeasurement) throws -> (StandardizedDatasetContent, LoadedMeasurement) {
        let encoded = try MeasurementTableCodec.encode(measurement)
        #expect(encoded.format == MeasurementTableCodec.format)
        let files = Dictionary(uniqueKeysWithValues: encoded.files.map { ($0.name, $0.data) })
        let decoded = try MeasurementTableCodec().decode(files: files)
        return (encoded, decoded)
    }

    private func randomValue(_ rng: inout SeededRNG) -> Double {
        switch rng.nextInt(in: 0...11) {
        case 0: return Double(bitPattern: 0x7FF8_0000_0000_0001 | (rng.nextUInt64() & 0x0000_FFFF))
        case 1: return .infinity
        case 2: return -.infinity
        case 3: return -0.0
        default: return rng.nextDouble(in: -1e6...1e6)
        }
    }

    private func randomUnit(_ rng: inout SeededRNG) -> PhysicalQuantityUnitTag {
        switch rng.nextInt(in: 0...7) {
        case 0: return .magneticField(.oersted)
        case 1: return .magneticField(.tesla)
        case 2: return .magneticField(.millitesla)
        case 3: return .temperature(.kelvin)
        case 4: return .temperature(.celsius)
        case 5: return .current(.milliampere)
        case 6: return .raw("ohm")
        default: return .undeclared
        }
    }

    private func assertContractEqual(_ actual: LoadedMeasurement, _ expected: LoadedMeasurement, context: String) {
        let note = Comment(rawValue: context)
        #expect(actual.format == expected.format, note)
        #expect(actual.rowCount == expected.rowCount, note)
        #expect(actual.diagnostics == expected.diagnostics, note)
        #expect(actual.signals.count == expected.signals.count, note)
        for (a, e) in zip(actual.signals, expected.signals) {
            #expect(a.stableSourceKey == e.stableSourceKey, note)
            #expect(a.rawLabel == e.rawLabel, note)
            #expect(a.sourceColumnIndex == e.sourceColumnIndex, note)
            #expect(a.sourceUnit == e.sourceUnit, note)
            #expect(a.physicalQuantityID == e.physicalQuantityID, note)
            #expect(a.instrumentChannelLabel == e.instrumentChannelLabel, note)
            #expect(a.values.map(\.bitPattern) == e.values.map(\.bitPattern), note)
        }
    }

    @Test("Seeded codec preserves contract values, order, identity, missing values, reordering, boundary rows, and idempotence")
    func seededMeasurementTableCodecContracts() throws {
        var rng = SeededRNG(state: Self.fixedSeed ^ 0x1234_5678_9ABC_DEF0)
        // Always include boundary row counts (0, 1) plus seeded sizes.
        var rowCounts = [0, 1, 2, 128]
        for _ in 0..<20 {
            rowCounts.append(rng.nextInt(in: 0...40))
        }

        for (trial, rowCount) in rowCounts.enumerated() {
            let colCount = rng.nextInt(in: 1...6)
            var columns: [MeasurementColumn] = (0..<colCount).map { idx in
                let values = (0..<rowCount).map { _ in randomValue(&rng) }
                let quantity: PhysicalQuantityID? = rng.nextBool() ? .externalMagneticField : nil
                let channel: String? = rng.nextBool() ? "ch\(idx)" : nil
                return MeasurementColumn(
                    stableSourceKey: "col_\(trial)_\(idx)",
                    rawLabel: rng.nextBool() ? "Col \(idx)" : nil,
                    sourceColumnIndex: idx,
                    values: values,
                    sourceUnit: randomUnit(&rng),
                    physicalQuantityID: quantity,
                    instrumentChannelLabel: channel
                )
            }
            let diagnostics: [MeasurementDiagnostic] = rng.nextBool() ? [
                MeasurementDiagnostic(code: "test.note", message: "synthetic", columnKey: columns[0].stableSourceKey, rowIndex: rowCount > 0 ? 0 : nil)
            ] : []
            let original = LoadedMeasurement(
                sourceFilePath: "/ignored/by/codec/\(trial).dat",
                format: .ppmsDAT,
                signals: columns,
                rowCount: rowCount,
                diagnostics: diagnostics
            )
            let context = "seed=\(Self.fixedSeed) trial=\(trial) rows=\(rowCount) cols=\(colCount)"

            // First normalization round-trip.
            let (encoded1, decoded1) = try encodeAndDecode(original)
            assertContractEqual(decoded1, original, context: context)

            // Repeated normalization must be idempotent (both contract and serialized bytes).
            let (encoded2, decoded2) = try encodeAndDecode(decoded1)
            assertContractEqual(decoded2, decoded1, context: context + " (repeat)")
            let note = Comment(rawValue: context)
            #expect(encoded2.files.map(\.name) == encoded1.files.map(\.name), note)
            for (f1, f2) in zip(encoded1.files, encoded2.files) {
                #expect(f1.data == f2.data, "\(context) file=\(f1.name)")
            }

            // Column reordering preserves values, units, and identities keyed by stableSourceKey.
            rng.shuffle(&columns)
            let reorderedColumns = columns.enumerated().map { newIdx, col in
                MeasurementColumn(
                    stableSourceKey: col.stableSourceKey,
                    rawLabel: col.rawLabel,
                    sourceColumnIndex: newIdx,
                    values: col.values,
                    sourceUnit: col.sourceUnit,
                    physicalQuantityID: col.physicalQuantityID,
                    instrumentChannelLabel: col.instrumentChannelLabel
                )
            }
            let reordered = LoadedMeasurement(
                sourceFilePath: "",
                format: .ppmsDAT,
                signals: reorderedColumns,
                rowCount: rowCount,
                diagnostics: diagnostics
            )
            let (_, decodedReordered) = try encodeAndDecode(reordered)
            let origByKey = Dictionary(uniqueKeysWithValues: decoded1.signals.map { ($0.stableSourceKey, $0) })
            #expect(decodedReordered.signals.count == decoded1.signals.count, "\(context) (reorder)")
            for (newIdx, col) in decodedReordered.signals.enumerated() {
                #expect(col.sourceColumnIndex == newIdx, "\(context) (reorder idx)")
                let orig = try #require(origByKey[col.stableSourceKey], "\(context) (reorder key)")
                #expect(col.rawLabel == orig.rawLabel, "\(context) (reorder label)")
                #expect(col.sourceUnit == orig.sourceUnit, "\(context) (reorder unit)")
                #expect(col.physicalQuantityID == orig.physicalQuantityID, "\(context) (reorder qty)")
                #expect(col.instrumentChannelLabel == orig.instrumentChannelLabel, "\(context) (reorder ch)")
                #expect(col.values.map(\.bitPattern) == orig.values.map(\.bitPattern), "\(context) (reorder bits)")
            }
        }
    }
}
