import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Verifies Layer-1 objective conversion rules (#936, #950): tolerant bad rows, non-fatal consistency notes, deterministic incomplete-scan detection, and new LVM/MR mapping profiles.
@Suite("Layer-1 objective conversion (#936)")
struct Layer1ObjectiveConversionTests {
    typealias P = P2a

    static let lvmFieldHeader = "Field 1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H Frequency_after is zurich "
        + "Field1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H"

    static func completeFieldOe(_ count: Int = 21, maxOe: Double = 20000) -> [Double] {
        // -max -> +max -> -max
        let half = max(2, count / 2)
        let up = (0..<half).map { -maxOe + 2 * maxOe * Double($0) / Double(half - 1) }
        let down = (1..<half).map { maxOe - 2 * maxOe * Double($0) / Double(half - 1) }
        return up + down
    }

    static func lvmField(
        fields: [Double], width: Int = 11, firstX: (Int) -> Double = { _ in 0.0087 },
        firstRH: (Int) -> Double = { _ in 12.31 }, secondX: (Int) -> Double = { _ in 0.0005 },
        extraRows: [String] = []
    ) -> Data {
        var lines = [lvmFieldHeader, " ", "Tableau:"]
        for (i, field) in fields.enumerated() {
            var cells = Array(repeating: "0", count: width)
            cells[0] = String(field)
            let x1 = firstX(i)
            cells[1] = String(x1)
            cells[3] = String(abs(x1))
            let x2 = secondX(i)
            cells[5] = String(x2)
            cells[7] = String(abs(x2))
            cells[9] = String(firstRH(i))
            if width > 10 { cells[10] = "317.3" }
            if width >= 21 {
                for j in 11..<21 { cells[j] = "999" }
            }
            lines.append(cells.joined(separator: "\t"))
        }
        lines.append(contentsOf: extraRows)
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    static func env(enabled: Set<String> = ["RT", "ahe", "3w", "MR"]) throws -> P2a.Env {
        let e = try P2a.makeEnv(enabled: enabled)
        try P2a.writeBook(e, RTFixtures.defaultBookText())
        return e
    }

    static func ingest(
        _ e: P2a.Env, name: String, bytes: Data, workflow: String?,
        conditions: [String: ContextConditionValue] = [:],
        channels: [String]? = nil,
        interpretation: [String: String] = [:]
    ) throws -> String {
        let file = try WP1SourceIngestTests.writeFile(bytes, name: name)
        return try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(
                    workflowID: workflow, workflowOrigin: workflow == nil ? .unknown : .manual,
                    conditions: conditions, interpretation: interpretation
                ),
                effectiveChannels: channels?.map { EffectiveChannel(id: $0) }
            ), rootURL: e.root
        ).sourceID
    }

    static func refusalCode(_ result: StandardizationResult) -> String? {
        if case let .notStandardized(code, _) = result { return code }
        return nil
    }

    static func csvRun(
        temperature: String, fields: [Double], plannedPoints: Int? = nil, pass: String = "0",
        harmonics: [String] = ["1", "2", "3"]
    ) -> Data {
        let header = P5aSlicingTests.header
        let lines = Self.csvLines(temperature: temperature, fields: fields, plannedPoints: plannedPoints ?? fields.count, pass: pass, harmonics: harmonics)
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(([header.joined(separator: ",")] + lines).joined(separator: "\r\n").utf8))
        return data
    }

    static func csvLines(
        temperature: String, fields: [Double], plannedPoints: Int, pass: String = "0",
        harmonics: [String] = ["1", "2", "3"]
    ) -> [String] {
        fields.enumerated().map { row, field in
            P5aSlicingTests.header.map { name -> String in
                switch name {
                case "target_angle_deg", "measured_angle_deg", "angle_index", "temperature_index": return "0"
                case "target_temperature_k": return temperature
                case "temperature_k": return temperature + ".01"
                case "loop": return "1"
                case "point": return String(row)
                case "points_per_loop": return String(plannedPoints)
                case "harmonic_pass": return pass
                case "target_field_oe", "measured_field_oe": return String(field)
                case "field_status", "temperature_status": return "stable"
                case "6221_measurement_condition": return "ON / sine"
                case "6221_output_on": return "True"
                case "6221_current_rms_ma": return "1.0"
                case "6221_frequency_hz": return "317.3"
                case "sr830_8_harmonic": return harmonics[0]
                case "sr830_9_harmonic": return harmonics[1]
                case "sr830_10_harmonic": return harmonics[2]
                case "sr830_8_x_v": return String(1e-3 + Double(row) * 1e-6)
                case "sr830_9_x_v": return String(2e-3 + Double(row) * 1e-6)
                case "sr830_10_x_v": return String(3e-3 + Double(row) * 1e-6)
                default: return "1.5"
                }
            }.joined(separator: ",")
        }
    }

    // MARK: 1. Individual bad rows never reject the whole file

    @Test("Zurich LVM keeps a short row as NaN instead of dropping or refusing")
    func lvmKeepsShortRow() throws {
        let bytes = Self.lvmField(fields: Self.completeFieldOe(), extraRows: ["100\t0.01\t0\t0.01\t0\t0\t0"])
        let loaded = try ZurichLVMLoader().load(fileURL: try WP1SourceIngestTests.writeFile(bytes, name: "short.lvm"))
        #expect(loaded.rowCount == Self.completeFieldOe().count + 1)
        #expect(loaded.diagnostics.contains { $0.code == "malformedRow.tooFewFields" })
        #expect(!loaded.diagnostics.contains { $0.code == "malformedRow.dropped" })
        #expect(loaded.signals[9].values.last?.isNaN == true)
        let adapted = try ZurichLVMStandardizationAdapter().load(sourceBytes: bytes, originalFileName: "short.lvm")
        #expect(adapted.rowCount == loaded.rowCount)
    }

    @Test("Delimited CSV keeps ragged rows and mixed non-numeric cells as NaN")
    func csvKeepsRaggedAndMixedRows() throws {
        let ragged = try DelimitedTextLoader().load(data: Data("a,b\n1,2\n3\n4,5,6\n".utf8), sourceFilePath: "r.csv")
        #expect(ragged.rowCount == 3)
        #expect(ragged.signals[1].values[1].isNaN)
        #expect(ragged.diagnostics.contains { $0.code == "malformedRow.tooFewFields" })
        #expect(ragged.diagnostics.contains { $0.code == "malformedRow.tooManyFields" })

        let mixed = try DelimitedTextLoader().load(data: Data("a,b\n1,10\nERR,20\n3,30\n".utf8), sourceFilePath: "m.csv")
        #expect(mixed.rowCount == 3)
        #expect(mixed.signals[0].values[0] == 1 && mixed.signals[0].values[1].isNaN && mixed.signals[0].values[2] == 3)
        #expect(mixed.diagnostics.contains { $0.code == DelimitedTextLoader.nonNumericCellDiagnostic })
    }

    @Test("PPMS DAT with malformed short/long row still standardizes")
    func ppmsToleratesMalformedRows() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let base = String(decoding: RTFixtures.ppms(), as: UTF8.self)
        let bytes = Data((base + "\n,99,0,10,0").utf8)
        let source = try Self.ingest(e, name: "badrow_RT.dat", bytes: bytes, workflow: "RT", channels: ["ch2"])
        let result = try P.standardize(e, source, name: "badrow_RT.dat")
        #expect(result.datasetIDs.count == 1)
    }

    // MARK: 2. Whole-file consistency/condition refusals removed

    @Test("LVM excitation current ignores a single outlier row and records a diagnostic")
    func currentOutlierDoesNotRefuse() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let fields = Self.completeFieldOe(31)
        let bytes = Self.lvmField(
            fields: fields,
            firstX: { _ in 0.0087 },
            firstRH: { i in i == 2 ? 9899.0 : (0.0087 / 0.0007071) }
        )
        let source = try Self.ingest(e, name: "outlier_3w.lvm", bytes: bytes, workflow: "3w")
        let result = try P.standardize(e, source, name: "outlier_3w.lvm")
        let id = try #require(result.datasetIDs.first)
        let resolved = try P.resolve(e, id)
        let current = try resolved.requireUniqueColumn(.init(quantity: .current, role: .excitation))
        #expect(abs(current.values[0] - 0.7071) < 0.01)
        guard case let .standardized(ds) = resolved.table else { Issue.record("expected standardized"); return }
        #expect(ds.diagnostics.contains { $0.code == "derived.currentOutlierRows" })
    }

    @Test("Consistency check mismatch records a diagnostic instead of refusing")
    func consistencyMismatchIsNonFatal() throws {
        let e = try P2a.makeEnv(profiles: [P2a.lvmProfile()]); defer { P.cleanup(e) }
        let bytes = P2a.lvm(extraRow: "0.001\t5\t0\t5\t0\t0\t0\t0\t0\t999")
        let source = try P2a.ingest(e, name: "a_RT.lvm", bytes: bytes, channels: nil)
        let result = try P2a.standardize(e, source, name: "a_RT.lvm")
        let id = try #require(result.datasetIDs.first)
        guard case let .standardized(ds) = try P2a.resolve(e, id).table else { Issue.record("expected standardized"); return }
        #expect(ds.diagnostics.contains { $0.code == "mapping.consistencyNote" })
    }

    @Test("CSV harmonic changing mid-run marks harmonic unknown instead of refusing")
    func harmonicChangeMarksUnknown() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let fields = Self.completeFieldOe(11)
        var rows = Self.csvLines(temperature: "70", fields: fields, plannedPoints: fields.count)
        let hIdx = P5aSlicingTests.header.firstIndex(of: "sr830_8_harmonic")!
        var lastCells = rows[rows.count - 1].components(separatedBy: ",")
        lastCells[hIdx] = "5"
        rows[rows.count - 1] = lastCells.joined(separator: ",")
        var bytes = Data([0xEF, 0xBB, 0xBF])
        bytes.append(Data(([P5aSlicingTests.header.joined(separator: ",")] + rows).joined(separator: "\r\n").utf8))
        let source = try Self.ingest(e, name: "hchange.csv", bytes: bytes, workflow: "3w")
        let result = try P.standardize(e, source, name: "hchange.csv", adapter: DelimitedTextStandardizationAdapter())
        let id = try #require(result.datasetIDs.first)
        guard case let .standardized(ds) = try P.resolve(e, id).table else { Issue.record("expected standardized"); return }
        let col8 = try #require(ds.columns.first { $0.rawLabel == "sr830_8_x_v" })
        #expect(col8.semantics?.harmonic == .unknown)
        #expect(ds.diagnostics.contains { $0.code == "mapping.harmonicNotConstant" })
    }

    @Test("CSV repeated condition run later in file splits into separate Datasets with #2 suffix")
    func repeatedSliceRunSplits() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let fields = Self.completeFieldOe(11)
        let rows = Self.csvLines(temperature: "300", fields: fields, plannedPoints: fields.count)
            + Self.csvLines(temperature: "200", fields: fields, plannedPoints: fields.count)
            + Self.csvLines(temperature: "300", fields: fields, plannedPoints: fields.count)
        var bytes = Data([0xEF, 0xBB, 0xBF])
        bytes.append(Data(([P5aSlicingTests.header.joined(separator: ",")] + rows).joined(separator: "\r\n").utf8))
        let source = try Self.ingest(e, name: "repeat.csv", bytes: bytes, workflow: "3w")
        let result = try P.standardize(e, source, name: "repeat.csv", adapter: DelimitedTextStandardizationAdapter())
        #expect(result.datasetIDs.count == 3)
        let keys = try P5aSlicingTests.sliceKeys(e)
        #expect(keys.count == 3 && keys[2].hasSuffix("#2"))
    }

    // MARK: 3. Deterministic incomplete-scan detection

    @Test("CSV checks planned points_per_loop and drops only the incomplete slice")
    func csvIncompleteSliceDropped() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let full = Self.completeFieldOe(13)
        let rows = Self.csvLines(temperature: "70", fields: full, plannedPoints: full.count)
            + Self.csvLines(temperature: "90", fields: Array(full.prefix(5)), plannedPoints: full.count)
            + Self.csvLines(temperature: "30", fields: full, plannedPoints: full.count)
        var bytes = Data([0xEF, 0xBB, 0xBF])
        bytes.append(Data(([P5aSlicingTests.header.joined(separator: ",")] + rows).joined(separator: "\r\n").utf8))
        let source = try Self.ingest(e, name: "partial_slice.csv", bytes: bytes, workflow: "3w")
        let result = try P.standardize(e, source, name: "partial_slice.csv", adapter: DelimitedTextStandardizationAdapter())
        #expect(result.datasetIDs.count == 2)
        let keys = try P5aSlicingTests.sliceKeys(e)
        #expect(keys.allSatisfy { !$0.contains("target_temperature_k=90|") })

        let allBad = Self.csvRun(temperature: "30", fields: Array(full.prefix(5)), plannedPoints: full.count)
        let badSrc = try Self.ingest(e, name: "all_inc.csv", bytes: allBad, workflow: "3w")
        let badRes = try P.standardize(e, badSrc, name: "all_inc.csv", adapter: DelimitedTextStandardizationAdapter())
        #expect(Self.refusalCode(badRes) == "incomplete_scan")
    }

    @Test("Field loop completeness rejects interrupted sweeps and accepts symmetric and zero-start loops")
    func fieldLoopCompleteness() {
        #expect(MeasurementCompleteness.checkFieldLoop(Self.completeFieldOe(21, maxOe: 20000)) == .complete)
        // Starts higher (+20k) then executes symmetric -15k -> +15k
        let offsetStart = [20000.0, 15000, 10000, 0, -10000, -15000, -10000, 0, 10000, 15000]
        #expect(MeasurementCompleteness.checkFieldLoop(offsetStart) == .complete)
        // Starts near zero (0 -> +20k -> -20k -> 0)
        let zeroStart = [0.0, 10000, 20000, 10000, 0, -10000, -20000, -10000, 0]
        #expect(MeasurementCompleteness.checkFieldLoop(zeroStart) == .complete)
        // Interrupted sweeps
        #expect(MeasurementCompleteness.checkFieldLoop([-25000, 0, 25000, 0, -20000]) != .complete)
        #expect(MeasurementCompleteness.checkFieldLoop([25000, 10000, 0, -9000]) != .complete)
        #expect(MeasurementCompleteness.checkFieldLoop([80000, 0, -80000, 0, 36000]) != .complete)
        #expect(MeasurementCompleteness.checkFieldLoop([25000, 24000]) != .complete)
    }

    @Test("Only the rotator sweep must cover a full turn, independent of device angles")
    func rotatorAndDeviceAreDistinct() throws {
        let rotator = try #require(PhysicalQuantityID(rawValue: "rotatorAngle"))
        #expect(rotator != .deviceAngle && rotator != .angleOffset)
        #expect(PhysicalQuantityRegistry.unitFamily(for: rotator) == .angle)
        let base = MeasurementTableFormatFreezeTests.mappedSample()
        let source = MeasurementTableFormatFreezeTests.unmappedSample()
        func check(_ quantity: PhysicalQuantityID, _ values: [Double]) -> MeasurementCompleteness.CheckResult {
            let axis = SemanticDatasetColumn(
                stableSourceKey: "col0", sourceColumnIndex: 0, rawLabel: nil, instrumentChannelLabel: nil,
                values: values, valueUnit: .angle(.degree), sourceUnit: .angle(.degree),
                semantics: .init(quantity: quantity, role: .sweepAxis, harmonic: .unspecified, component: nil,
                                 amplitudeBasis: nil, valueOrigin: .measured, channelSlot: "file"))
            let data = StandardizedTableDataset(
                loaderFormat: .zurichLVM, rowCount: values.count, columns: [axis], diagnostics: [],
                rawMetadata: nil, mappingProvenance: base.mappingProvenance, effectiveContext: base.effectiveContext)
            return MeasurementCompleteness.checkMappedSlice(data, source: source)
        }
        #expect(check(rotator, [0, 90, 180]) != .complete)
        #expect(check(rotator, [0, 90, 180, 270, 360]) == .complete)
        #expect(check(.deviceAngle, [0, 45, 90]) == .complete)
    }

    @Test("Angle rotation completeness requires full 360° span")
    func angleRotationCompleteness() {
        #expect(MeasurementCompleteness.checkAngleRotation([0, 90, 180, 270, 360]) == .complete)
        #expect(MeasurementCompleteness.checkAngleRotation([0, 5]) != .complete)
        #expect(MeasurementCompleteness.checkAngleRotation([0, 180, 355]) != .complete)
    }

    @Test("Registered incomplete disposition refuses IV sweep; header-only remains no_data_rows")
    func registeredIncompleteAndHeaderOnly() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let shortIV = Data("I\t1st X\t1st Y\t1st R\t1st Theta\t2nd X\t2nd Y\t2nd R\t2nd Theta\t1st R_H\tFrequency_after\n\nTableau:\n0.001\t1\t0\t1\t0\t0\t0\t0\t0\t1000\t10\n0.002\t2\t0\t2\t0\t0\t0\t0\t0\t1000\t10\n".utf8)
        let allowed = try Self.ingest(e, name: "short_IV.lvm", bytes: shortIV, workflow: "IV")
        #expect(try P.standardize(e, allowed, name: "short_IV.lvm").datasetIDs.count == 1)

        let marked = try Self.ingest(e, name: "reg_IV.lvm", bytes: shortIV, workflow: "IV", interpretation: [StandardizationDisposition.interpretationKey: "incomplete"])
        #expect(Self.refusalCode(try P.standardize(e, marked, name: "reg_IV.lvm")) == "incomplete_scan")

        let headerOnly = Data("I\t1st X\t1st Y\t1st R\t1st Theta\t2nd X\t2nd Y\t2nd R\t2nd Theta\t1st R_H\tFrequency_after\n\nTableau:\n".utf8)
        let emptySrc = try Self.ingest(e, name: "empty_IV.lvm", bytes: headerOnly, workflow: "IV")
        #expect(Self.refusalCode(try P.standardize(e, emptySrc, name: "empty_IV.lvm")) == "no_data_rows")
    }

    // MARK: 4. MR and #950 LVM profiles + 21-column support

    @Test("MR PPMS DAT standardizes through mr_ppms_resistivity and refuses empty channel")
    func mrStandardizes() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        #expect(StandardizationAdapterRegistry.adapter(fileName: "ch2_MR.dat", confirmedWorkflowID: "MR") != nil)
        let fields = Self.completeFieldOe(11)
        let header = RTFixtures.ppmsHeader()
        var lines = ["[Header]", "BYAPP, Resistivity", "[Data]", header.joined(separator: ",")]
        for (i, h) in fields.enumerated() {
            var cells = Array(repeating: "", count: 23)
            cells[1] = String(i)
            cells[3] = "10"
            cells[4] = String(h)
            cells[20] = String(100.0 + Double(i))  // Bridge 2 Resistance
            lines.append(cells.joined(separator: ","))
        }
        let bytes = Data(lines.joined(separator: "\n").utf8)
        let source = try Self.ingest(e, name: "ch2_MR.dat", bytes: bytes, workflow: "MR", channels: ["ch2"])
        let result = try P.standardize(e, source, name: "ch2_MR.dat")
        let id = try #require(result.datasetIDs.first)
        let resolved = try P.resolve(e, id)
        let rxx = try resolved.requireUniqueColumn(.init(quantity: .rxx, role: .longitudinal, channelID: "ch2"))
        #expect(rxx.values.count == fields.count && rxx.semantics.harmonic == .dc)

        let emptyCh3 = try Self.ingest(e, name: "ch3_MR.dat", bytes: bytes, workflow: "MR", channels: ["ch3"])
        #expect(Self.refusalCode(try P.standardize(e, emptyCh3, name: "ch3_MR.dat")) == "missing_required_signal")
    }

    @Test("21-column LVM ignores Zurich columns 11..20 and supports #950 profiles")
    func twentyOneColumnAnd950Profiles() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let fields = Self.completeFieldOe(11)
        let bytes21 = Self.lvmField(fields: fields, width: 21)

        // 3ω-only on 21-column file
        let s3 = try Self.ingest(e, name: "old21_3w.lvm", bytes: bytes21, workflow: "3w",
                                 conditions: ["temperature": ContextConditionValue(value: "70K", origin: .manual)],
                                 interpretation: [StandardizationDisposition.interpretationKey: "profile:threeomega_zurich_lvm_21col_3omega_only"])
        let id3 = try #require(try P.standardize(e, s3, name: "old21_3w.lvm").datasetIDs.first)
        let res3 = try P.resolve(e, id3)
        #expect(try ThreeOmegaStandardReader.availableHarmonics(res3) == [3])
        let reading3 = try ThreeOmegaStandardReader().read(res3, harmonic: 3)
        #expect(reading3.warnings.contains(ThreeOmegaStandardReader.noFirstHarmonicNote))
        if case let .standardized(ds) = res3.table {
            #expect(ds.columns.filter { $0.sourceColumnIndex >= 11 && $0.sourceColumnIndex < 21 }.allSatisfy { $0.semantics == nil })
        }

        // 1ω-only on 21-column file
        let s1 = try Self.ingest(e, name: "old21_1w.lvm", bytes: bytes21, workflow: "3w",
                                 interpretation: [StandardizationDisposition.interpretationKey: "profile:threeomega_zurich_lvm_21col_1omega_only"])
        let id1 = try #require(try P.standardize(e, s1, name: "old21_1w.lvm").datasetIDs.first)
        #expect(try ThreeOmegaStandardReader.availableHarmonics(try P.resolve(e, id1)) == [1])
    }

    @Test("ahe_zurich_lvm, 3w_only, 2nd_only_3omega, and 2w_only profiles standardize cleanly")
    func additionalLVMProfiles() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let fields = Self.completeFieldOe(11)
        let bytes = Self.lvmField(fields: fields)

        // ahe_zurich_lvm
        let sa = try Self.ingest(e, name: "old_ahe.lvm", bytes: bytes, workflow: "ahe")
        let ida = try #require(try P.standardize(e, sa, name: "old_ahe.lvm").datasetIDs.first)
        let resa = try P.resolve(e, ida)
        _ = try resa.requireUniqueColumn(.init(quantity: .rxy, role: .transverse, harmonic: .order(1)))
        _ = try resa.requireUniqueColumn(.init(quantity: .current, role: .excitation))

        // threeomega_zurich_lvm_3omega_only
        let s3 = try Self.ingest(e, name: "dup_3w.lvm", bytes: bytes, workflow: "3w",
                                 interpretation: [StandardizationDisposition.interpretationKey: "profile:threeomega_zurich_lvm_3omega_only"])
        let id3 = try #require(try P.standardize(e, s3, name: "dup_3w.lvm").datasetIDs.first)
        #expect(try ThreeOmegaStandardReader.availableHarmonics(try P.resolve(e, id3)) == [3])

        // threeomega_zurich_lvm_2omega_only
        let s2 = try Self.ingest(e, name: "old_2w.lvm", bytes: bytes, workflow: "3w",
                                 interpretation: [StandardizationDisposition.interpretationKey: "profile:threeomega_zurich_lvm_2omega_only"])
        let id2 = try #require(try P.standardize(e, s2, name: "old_2w.lvm").datasetIDs.first)
        #expect(try ThreeOmegaStandardReader.availableHarmonics(try P.resolve(e, id2)) == [2])

        // threeomega_zurich_lvm_2nd_only_3omega (1st lock-in is zero, current comes from confirmed context condition)
        let zero1st = Self.lvmField(fields: fields, firstX: { _ in 0 }, firstRH: { _ in 0 }, secondX: { _ in 0.0004 })
        let sz = try Self.ingest(e, name: "zero1st_3w.lvm", bytes: zero1st, workflow: "3w",
                                 conditions: [
                                     "temperature": ContextConditionValue(value: "70K", origin: .manual),
                                     "current": ContextConditionValue(value: "1mA", origin: .manual)
                                 ],
                                 interpretation: [StandardizationDisposition.interpretationKey: "profile:threeomega_zurich_lvm_2nd_only_3omega"])
        let idz = try #require(try P.standardize(e, sz, name: "zero1st_3w.lvm").datasetIDs.first)
        let resz = try P.resolve(e, idz)
        let rdz = try ThreeOmegaStandardReader().read(resz, harmonic: 3)
        #expect(abs(rdz.signals.iRms - 1e-3 / 2.0.squareRoot()) < 1e-6)
        #expect(rdz.warnings.contains(ThreeOmegaStandardReader.noFirstHarmonicNote))
    }
}
