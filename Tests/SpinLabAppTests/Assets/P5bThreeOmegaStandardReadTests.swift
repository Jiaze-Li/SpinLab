import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Task 11 P5b §2 (1–3) — the 3ω analysis reads a standard Dataset and reaches the same numbers as the
/// V1 LVM path, whichever file format the Dataset came from. All numbers are invented.
@Suite("3ω standard Dataset read")
struct P5bThreeOmegaStandardReadTests {
    typealias P = P2a

    // MARK: Synthetic physics (a hysteretic Hall loop with a linear background)

    static let iRms = 0.5e-3 / 2.0.squareRoot() * 2   // A; peak 1 mA ↔ 0.7071 mA rms

    /// +H → −H → +H, `steps` points a leg, in oersted.
    static func fieldsOe(steps: Int = 24, legs: Int = 1) -> [Double] {
        var out: [Double] = []
        for _ in 0..<legs {
            for i in 0..<steps { out.append(10000 - 20000 * Double(i) / Double(steps)) }
            for i in 0..<steps { out.append(-10000 + 20000 * Double(i) / Double(steps)) }
        }
        out.append(10000)
        return out
    }

    /// Hall resistance (ohm) and the 3ω voltage (V) at a point of the sweep; `descending` is the branch.
    static func signals(_ fields: [Double]) -> (r1: [Double], v1: [Double], v3: [Double]) {
        var r1: [Double] = [], v1: [Double] = [], v3: [Double] = []
        for (i, h) in fields.enumerated() {
            let descending = i + 1 < fields.count ? fields[i + 1] < h : false
            let state = tanh((h - (descending ? -1 : 1) * 1500) / 600)
            let r = 0.8 + 2.5 * state + 3e-5 * h
            r1.append(r)
            v1.append(r * iRms)
            v3.append(2e-7 * state + 4e-11 * h + 1e-8)
        }
        return (r1, v1, v3)
    }

    static func g(_ x: Double) -> String { String(format: "%.17g", x) }

    // MARK: Files

    static func lvm(_ fields: [Double], currentScale: Double = 1, badRow: Int? = nil, v3Scale: Double = 1) -> Data {
        let s = signals(fields)
        let header = P5aLVMDispositionTests.headerLine
        var lines = [header, " ", " "]
        for i in fields.indices {
            var cells = Array(repeating: "0.002", count: 11)
            cells[0] = g(fields[i]); cells[1] = g(s.v1[i]); cells[5] = g(s.v3[i] * v3Scale); cells[9] = g(s.r1[i] * currentScale * (i == badRow ? 10 : 1))
            cells[10] = "317.2"
            lines.append(cells.joined(separator: "\t"))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// The column that carries a lock-in's loop: Y when it records 2ω, else X. The other one stays flat.
    static func signalColumn(_ instrument: String, harmonic: String) -> String { "sr830_\(instrument)_\(harmonic == "2" ? "y" : "x")_v" }

    /// `instruments` keeps only those SR830 lock-ins' columns (a file that recorded one lock-in has no others).
    static func csv(
        _ fields: [Double], harmonics: [String] = ["1", "2", "3"], temperature: String = "10", instruments: Set<String> = ["8", "9", "10"]
    ) -> Data {
        let s = signals(fields)
        let header = P5aSlicingTests.header.filter { name in
            guard name.hasPrefix("sr830_") else { return true }
            return instruments.contains(String(name.dropFirst("sr830_".count).prefix { $0 != "_" }))
        }
        var lines = [header.joined(separator: ",")]
        for (row, field) in fields.enumerated() {
            let cells = header.map { name -> String in
                switch name {
                case "target_angle_deg", "measured_angle_deg", "angle_index", "temperature_index": return "0"
                case "target_temperature_k": return temperature
                case "temperature_k": return temperature + ".01"
                case "loop": return "1"
                case "point": return String(row)
                case "points_per_loop": return String(fields.count)
                case "harmonic_pass": return "0"
                case "target_field_oe", "measured_field_oe": return g(field)
                case "field_status", "temperature_status": return "stable"
                case "6221_measurement_condition": return "ON / sine setpoint 0.1 mA RMS / 317.3 Hz"
                case "6221_output_on": return "True"
                case "6221_current_rms_ma": return g(iRms * 1e3)
                case "6221_frequency_hz": return "317.3"
                case "sr830_8_harmonic": return harmonics[0]
                case "sr830_9_harmonic": return harmonics[1]
                case "sr830_10_harmonic": return harmonics[2]
                case "sr830_8_x_v": return g(s.v1[row])
                case signalColumn("9", harmonic: harmonics[1]): return g(s.v1[row] * 0.1)
                case signalColumn("10", harmonic: harmonics[2]): return g(s.v3[row])
                default: return "1.5"
                }
            }
            lines.append(cells.joined(separator: ","))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// The file was read but the standardizer produced no Dataset (it refuses the layout).
    struct NotStandardized: Error {}

    static func env() throws -> P2a.Env { try P5aLVMDispositionTests.env() }

    static func conditions(device: String? = "30deg", temperature: String? = "10", current: String? = "1") -> [String: ContextConditionValue] {
        var out: [String: ContextConditionValue] = [:]
        if let device { out["device"] = ContextConditionValue(value: device, origin: .manual) }
        if let temperature { out["temperature"] = ContextConditionValue(value: temperature, origin: .manual) }
        if let current { out["current"] = ContextConditionValue(value: current, origin: .manual) }
        return out
    }

    /// Ingests, standardizes and resolves one Dataset.
    static func dataset(
        _ e: P2a.Env, lvm bytes: Data? = nil, csv csvBytes: Data? = nil, conditions: [String: ContextConditionValue],
        sampleUID: String? = nil
    ) throws -> ResolvedMeasurement {
        let name = bytes != nil ? "SL1_30deg_3w_10K.lvm" : "PPMS_20261029_132550.csv"
        let file = try WP1SourceIngestTests.writeFile(bytes ?? csvBytes!, name: name)
        let source = try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: sampleUID ?? e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(workflowID: "3w", workflowOrigin: .manual, conditions: conditions),
                effectiveChannels: nil
            ), rootURL: e.root
        ).sourceID
        let adapter: any AssetStandardizationAdapter = bytes != nil ? ZurichLVMStandardizationAdapter() : DelimitedTextStandardizationAdapter()
        let result = try P2a.standardize(e, source, name: name, adapter: adapter)
        guard let id = result.datasetIDs.first else { throw NotStandardized() }
        return try P.resolve(e, id)
    }

    /// The V1 route: the real LVM parser and fitter on the same bytes.
    static func v1Result(_ bytes: Data, temperature: Double = 10) throws -> ThreeOmegaFieldSweepResult {
        let url = try WP1SourceIngestTests.writeFile(bytes, name: "SL1_30deg_3w_T_10 K.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url, temperatureOverride: temperature, kindOverride: .fieldSweep)
        return ThreeOmegaFitUseCase().process(file: file, deviceOverride: "30deg")
    }

    static func v2Result(_ resolved: ResolvedMeasurement, harmonic: Int = 3) throws -> (ThreeOmegaFieldSweepResult, ThreeOmegaStandardReader.Reading) {
        let reading = try ThreeOmegaStandardReader().read(resolved, harmonic: harmonic)
        return (ThreeOmegaFitUseCase().process(signals: reading.signals), reading)
    }

    static func close(_ a: Double?, _ b: Double?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        if a.isNaN && b.isNaN { return true }
        return abs(a - b) <= 1e-9 * max(abs(a), abs(b), 1e-300)
    }

    static func same(_ a: ThreeOmegaFieldSweepResult, _ b: ThreeOmegaFieldSweepResult) -> Bool {
        close(a.rahe1omega, b.rahe1omega) && close(a.rahe1omegaWA, b.rahe1omegaWA) && close(a.hc1omega, b.hc1omega)
            && close(a.hc3omega, b.hc3omega) && close(a.v3omegaWindow, b.v3omegaWindow) && close(a.v3omegaFit, b.v3omegaFit)
            && close(a.iRms, b.iRms) && a.temperatureK == b.temperatureK
            && a.hField.count == b.hField.count && zip(a.r3omega, b.r3omega).allSatisfy { close($0, $1) }
            && zip(a.r1omega, b.r1omega).allSatisfy { close($0, $1) }
    }

    // MARK: Acceptance 1 and 2

    @Test("The LVM Dataset gives the V1 numbers: RAHE, Hc, V3ω, I_rms")
    func lvmMatchesV1() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let bytes = Self.lvm(Self.fieldsOe())
        let (v2, reading) = try Self.v2Result(try Self.dataset(e, lvm: bytes, conditions: Self.conditions()))
        let v1 = try Self.v1Result(bytes)
        #expect(Self.same(v1, v2))
        #expect(v1.rahe1omega != nil && v1.hc1omega != nil && v1.hc3omega != nil && v1.v3omegaFit != nil)
        #expect(reading.input.concerns.isEmpty)
        #expect(reading.input.device == "30deg" && v2.device == "30deg")
    }

    @Test("The CSV Dataset of the same measurement gives the same numbers as the LVM Dataset")
    func csvMatchesLVM() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let fields = Self.fieldsOe()
        let (fromLVM, _) = try Self.v2Result(try Self.dataset(e, lvm: Self.lvm(fields), conditions: Self.conditions()))
        let (fromCSV, _) = try Self.v2Result(try Self.dataset(e, csv: Self.csv(fields), conditions: Self.conditions(temperature: nil, current: nil)))
        #expect(Self.same(fromLVM, fromCSV))
    }

    // MARK: Acceptance 3

    @Test("A harmonic the data does not have, and 1ω as the analysed harmonic, are refused with the reason")
    func harmonicChoice() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let resolved = try Self.dataset(e, csv: Self.csv(Self.fieldsOe()), conditions: Self.conditions(temperature: nil, current: nil))
        #expect(try ThreeOmegaStandardReader.availableHarmonics(resolved) == [1, 2, 3])
        #expect(throws: ThreeOmegaStandardReadError.harmonicNotAvailable(requested: 4, available: [1, 2, 3])) {
            try ThreeOmegaStandardReader().read(resolved, harmonic: 4)
        }
        #expect(throws: ThreeOmegaStandardReadError.harmonicNeedsHigherOrder) { try ThreeOmegaStandardReader().read(resolved, harmonic: 1) }
        let (second, reading) = try Self.v2Result(resolved, harmonic: 2)
        #expect(reading.input.harmonic == 2 && second.rahe1omega != nil)
    }

    @Test("2ω is read from Y and 3ω from X; the other component never replaces the signal, and is only a phase note")
    func signalComponent() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let fields = Self.fieldsOe()
        let s = Self.signals(fields)
        /// The shared file with the values of the named columns replaced.
        func file(_ values: [String: [Double]], without dropped: String? = nil) -> Data {
            let rows = String(decoding: Self.csv(fields), as: UTF8.self).components(separatedBy: "\r\n").filter { !$0.isEmpty }.map { $0.components(separatedBy: ",") }
            let out = rows.enumerated().map { index, row in
                zip(rows[0], row).filter { $0.0 != dropped }
                    .map { name, cell in index == 0 ? cell : values[name].map { Self.g($0[index - 1]) } ?? cell }.joined(separator: ",")
            }
            return Data((out.joined(separator: "\r\n") + "\r\n").utf8)
        }
        let conditions = Self.conditions(temperature: nil, current: nil)
        let opposite = s.v3.map { $0 * -3 }
        let both = try Self.dataset(e, csv: file(["sr830_9_y_v": s.v3, "sr830_9_x_v": opposite, "sr830_10_x_v": s.v3, "sr830_10_y_v": opposite]), conditions: conditions)
        let (second, reading2) = try Self.v2Result(both, harmonic: 2)
        let (third, reading3) = try Self.v2Result(both, harmonic: 3)
        #expect(zip(reading2.signals.vN, s.v3).allSatisfy { Self.close($0, $1) } && zip(reading3.signals.vN, s.v3).allSatisfy { Self.close($0, $1) })
        #expect(second.v3omegaFit != nil && Self.close(second.v3omegaFit, third.v3omegaFit) && Self.close(second.hc3omega, third.hc3omega))
        #expect(reading2.warnings.contains { $0.contains("2ω in-phase X") && $0.contains(ThreeOmegaStandardReader.phaseDiagnosticMark) })
        #expect(reading3.warnings.contains { $0.contains("3ω quadrature Y") && $0.contains(ThreeOmegaStandardReader.phaseDiagnosticMark) })

        // No 2ω Y column: 2ω is missing, not read from X.
        let other = try Self.env(); defer { P.cleanup(other) }
        let withoutY = try Self.dataset(other, csv: file(["sr830_9_x_v": s.v3], without: "sr830_9_y_v"), conditions: conditions)
        #expect(try ThreeOmegaStandardReader.availableHarmonics(withoutY) == [1, 3])
        let refusal = ThreeOmegaStandardReadError.harmonicNotAvailable(requested: 2, available: [1, 3])
        #expect(throws: refusal) { try ThreeOmegaStandardReader().read(withoutY, harmonic: 2) }
        #expect(refusal.errorDescription?.contains("no 2ω Y signal") == true)
    }

    @Test("Two lock-ins on the same harmonic are refused for that harmonic only")
    func sameHarmonicTwice() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let resolved = try Self.dataset(
            e, csv: Self.csv(Self.fieldsOe(), harmonics: ["1", "3", "3"]), conditions: Self.conditions(temperature: nil, current: nil)
        )
        #expect(throws: ThreeOmegaStandardReadError.sameHarmonicTwice(3)) { try ThreeOmegaStandardReader().read(resolved, harmonic: 3) }
    }

    @Test("More than one loop is read and flagged for confirmation; a single loop with chatter near zero is not")
    func loops() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let two = try Self.dataset(e, csv: Self.csv(Self.fieldsOe(legs: 2)), conditions: Self.conditions(temperature: nil, current: nil))
        #expect(try ThreeOmegaStandardReader().read(two, harmonic: 3).input.concerns.contains { $0.contains("4 half-loops") })
        #expect(ThreeOmegaStandardReader.halfLoops(field: Self.fieldsOe()) == 2)
        var chatter = Self.fieldsOe()
        chatter[11] = 120; chatter[12] = -80; chatter[13] = 60   // wiggles around zero on the way down
        #expect(ThreeOmegaStandardReader.halfLoops(field: chatter) == 2)
    }

    @Test("The LVM Dataset carries the excitation current computed from the file; no typed current is needed or read")
    func lvmCurrentColumn() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let disagreeing = try Self.dataset(e, lvm: Self.lvm(Self.fieldsOe()), conditions: Self.conditions(current: "2"))
        #expect(Self.close(try Self.v2Result(disagreeing).0.iRms, Self.iRms))
        let other = try Self.env(); defer { P.cleanup(other) }
        let resolved = try Self.dataset(other, lvm: Self.lvm(Self.fieldsOe()), conditions: Self.conditions(current: nil))
        let column = try resolved.requireUniqueColumn(SemanticColumnQuery(quantity: .current, role: .excitation))
        #expect(column.semantics.amplitudeBasis == .rms && column.canonicalUnit == .current(.milliampere))
        #expect(column.values.count == Self.fieldsOe().count && column.values.allSatisfy { Self.close($0, Self.iRms * 1e3) })
        let (result, reading) = try Self.v2Result(resolved)
        #expect(Self.close(result.iRms, Self.iRms) && reading.input.concerns.isEmpty)
    }

    @Test("An LVM with one outlier current row standardizes using median inliers; zero resistance stays refused")
    func inconsistentCurrent() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let resolved = try Self.dataset(e, lvm: Self.lvm(Self.fieldsOe(), badRow: 7), conditions: Self.conditions())
        let (result, _) = try Self.v2Result(resolved)
        #expect(Self.close(result.iRms, Self.iRms))
        guard case let .standardized(ds) = resolved.table else { Issue.record("expected standardized"); return }
        #expect(ds.diagnostics.contains { $0.code == "derived.currentOutlierRows" })
        let other = try Self.env(); defer { P.cleanup(other) }
        #expect(throws: NotStandardized.self) {
            try Self.dataset(other, lvm: Self.lvm(Self.fieldsOe(), currentScale: 0), conditions: Self.conditions())
        }
    }

    @Test("A standard hit goes through the Workbench ingest use case and matches the V1 hit of the same file")
    func ingestUseCase() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let bytes = Self.lvm(Self.fieldsOe())
        let resolved = try Self.dataset(e, lvm: bytes, conditions: Self.conditions())
        let ref = WorkbenchInputRef.datasetV2(
            datasetID: resolved.identity.datasetID, sourceID: resolved.identity.sourceID, sampleUID: resolved.identity.sampleUID,
            originalFileName: resolved.identity.originalFileName, channelIDs: ["file"]
        )
        func hit(_ ref: WorkbenchInputRef?, path: String) -> WorkflowMeasurementSearchHit {
            WorkflowMeasurementSearchHit(
                sidecarPath: "", measurementFilePath: path, sourceFilePath: path, workflowID: "3w", workflowDisplayName: "3ω",
                workflowCanonicalID: "3w", batchID: "B", sampleKey: "SL1", sampleSubstrate: "", conditions: resolved.conditions,
                channels: ["file"], appliedAt: .distantPast, inputRef: ref
            )
        }
        let v2 = IngestThreeOmegaSelectionsUseCase().execute(
            hits: [hit(ref, path: "")], harmonic: 3, resolveStandard: { _ in resolved }
        )
        let url = try WP1SourceIngestTests.writeFile(bytes, name: "SL1_30deg_3w_T_10 K.lvm")
        let v1 = IngestThreeOmegaSelectionsUseCase().execute(hits: [hit(nil, path: url.path)])
        let a = try #require(v1.fieldSweeps.first), b = try #require(v2.fieldSweeps.first)
        #expect(Self.same(a, b))
        #expect(b.standardInput?.datasetID == resolved.identity.datasetID && b.sourceFilePath == resolved.identity.datasetID)
        #expect(v2.devices == ["30deg"])

        // Not reachable without the Library seam, and a read failure is a warning, never a number.
        let none = IngestThreeOmegaSelectionsUseCase().execute(hits: [hit(ref, path: "")], harmonic: 3, resolveStandard: nil)
        #expect(none.fieldSweeps.isEmpty && none.warnings.contains { $0.hasPrefix("Skipped [") })
        let wrongHarmonic = IngestThreeOmegaSelectionsUseCase().execute(hits: [hit(ref, path: "")], harmonic: 5, resolveStandard: { _ in resolved })
        #expect(wrongHarmonic.fieldSweeps.isEmpty && wrongHarmonic.warnings.joined().contains("no 5ω signal"))
        #expect(wrongHarmonic.warnings.first?.hasPrefix(IngestThreeOmegaSelectionsUseCase.nothingAnalysedPrefix) == true)

        // Every file's Sample is in the Trash: the run says first that nothing was analysed, and why (#391).
        let trashedSample = ResolvedMeasurement(
            table: resolved.table, identity: resolved.identity, workflowID: resolved.workflowID, conditions: resolved.conditions,
            effectiveChannels: resolved.effectiveChannels, isSampleTrashed: true, sourceAvailability: resolved.sourceAvailability
        )
        let trashed = IngestThreeOmegaSelectionsUseCase().execute(hits: [hit(ref, path: "")], harmonic: 3, resolveStandard: { _ in trashedSample })
        #expect(trashed.fieldSweeps.isEmpty)
        let summary = try #require(trashed.warnings.first)
        #expect(summary.hasPrefix(IngestThreeOmegaSelectionsUseCase.nothingAnalysedPrefix) && summary.contains("in the Trash"))
        #expect(trashed.warnings.contains { $0.hasPrefix("Skipped [") })
        #expect(IngestThreeOmegaSelectionsUseCase.runMessage(trashed) == summary)
        #expect(IngestThreeOmegaSelectionsUseCase.runMessage(v2).hasPrefix("Analyzed 1 field-sweep file(s)"))
        // A run that analysed something carries no such summary.
        #expect(!v2.warnings.contains { $0.hasPrefix(IngestThreeOmegaSelectionsUseCase.nothingAnalysedPrefix) })
    }

    @Test("A sweep that starts and ends inside the band is one loop; one and a half loops are refused")
    func loopsInsideBand() {
        let loop = [2000.0, 6000, 10000, 6000, 0, -6000, -10000, -6000, 0, 6000, 10000, 6000, 2000]
        #expect(ThreeOmegaStandardReader.halfLoops(field: loop) == 2)
        #expect(ThreeOmegaStandardReader.halfLoops(field: loop + [0, -6000, -10000]) == 3)
    }

    @Test("The workflow name does not matter: the same columns under another name or none give the same reading")
    func nameDoesNotMatter() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let resolved = try Self.dataset(e, csv: Self.csv(Self.fieldsOe()), conditions: Self.conditions(temperature: nil, current: nil))
        for name in ["ahe", nil] {
            let other = ResolvedMeasurement(
                table: resolved.table, identity: resolved.identity, workflowID: name, conditions: resolved.conditions,
                effectiveChannels: resolved.effectiveChannels, isSampleTrashed: false, sourceAvailability: resolved.sourceAvailability
            )
            for n in [2, 3] {
                let expected = try ThreeOmegaStandardReader().read(resolved, harmonic: n)
                let reading = try ThreeOmegaStandardReader().read(other, harmonic: n)
                #expect(reading.signals.vN == expected.signals.vN && reading.signals.iRms == expected.signals.iRms && reading.input == expected.input)
            }
        }
    }
}

@Suite("Device names and effective dimensions")
struct P5bDeviceDimensionTests {
    @Test("Angle spellings agree; a number alone is a device with an unknown angle; free text is not a device")
    func keys() {
        for text in ["30deg", "30", "30.0", " 30° ", "30 DEG"] { #expect(SampleDeviceKey(conditionText: text) == SampleDeviceKey(angleDeg: 30)) }
        #expect(SampleDeviceKey(conditionText: "-15deg") == SampleDeviceKey(angleDeg: -15))
        #expect(SampleDeviceKey(conditionText: "device2") == SampleDeviceKey(number: 2))
        #expect(SampleDeviceKey(conditionText: "device_10") == SampleDeviceKey(number: 10))
        for text in ["wafer", "", "abc30deg", "30 mm"] { #expect(SampleDeviceKey(conditionText: text) == nil) }
        #expect(SampleDeviceKey(conditionText: "180deg") != SampleDeviceKey(conditionText: "0deg"))
    }

    @Test("A row's own value wins, the Sample default fills the rest and is not copied, and an unknown device has no dimensions")
    func inheritance() throws {
        var geometry = SampleDeviceGeometry()
        geometry.defaults = .init(lxxUm: 100, lxyUm: 20, thicknessNm: 5)
        geometry.devices = [
            .init(angleDeg: 0), .init(angleDeg: 30, lxxUm: 150), .init(number: 2), .init(angleDeg: 90, number: 3),
        ]
        let zero = try #require(geometry.effectiveDimensions(for: SampleDeviceKey(angleDeg: 0)))
        #expect(zero.lxxUm == .init(value: 100, origin: .sampleDefault) && zero.isComplete)
        let thirty = try #require(geometry.effectiveDimensions(for: SampleDeviceKey(angleDeg: 30)))
        #expect(thirty.lxxUm == .init(value: 150, origin: .deviceRow) && thirty.lxyUm?.origin == .sampleDefault)
        geometry.defaults.lxxUm = 120   // the inherited value follows; the overridden one does not
        #expect(geometry.effectiveDimensions(for: SampleDeviceKey(angleDeg: 0))?.lxxUm?.value == 120)
        #expect(geometry.effectiveDimensions(for: SampleDeviceKey(angleDeg: 30))?.lxxUm?.value == 150)
        #expect(geometry.effectiveDimensions(for: SampleDeviceKey(number: 2)) != nil)
        #expect(geometry.effectiveDimensions(for: SampleDeviceKey(angleDeg: 90)) != nil)   // one row agrees on the angle
        #expect(geometry.effectiveDimensions(for: SampleDeviceKey(angleDeg: 60)) == nil)
        geometry.defaults = .init()
        #expect(geometry.effectiveDimensions(for: SampleDeviceKey(angleDeg: 0))?.missingNames == ["Lxx", "Lxy", "d"])
    }
}

@Suite("3ω α/β plan for standard sweeps")
struct P5bScalingPlanTests {
    static func sweep(device: String?, temperature: Double, harmonic: Int = 3, concern: String? = nil, sample: String = "S1") -> ThreeOmegaFieldSweepResult {
        var s = ThreeOmegaFitUseCase().process(signals: ThreeOmegaFitUseCase.Signals(
            temperatureK: temperature, device: device ?? "", field: [1, 0, -1, 0, 1], v1: [1, 0, -1, 0, 1], vN: [1, 0, -1, 0, 1],
            rHall: [1, 0, -1, 0, 1], iRms: 1e-3
        ))
        s.standardInput = ThreeOmegaStandardInput(
            datasetID: "d\(Int(temperature))\(device ?? "x")", revision: 1, sourceID: "s", sampleUID: sample, harmonic: harmonic,
            device: device, concerns: concern.map { [$0] } ?? []
        )
        return s
    }

    static let rt = ThreeOmegaRTResult(device: "30deg", temperatureK: [5, 300], rxx: [10, 20])
    static func table() -> [String: SampleDeviceGeometry?] {
        var g = SampleDeviceGeometry()
        g.defaults = .init(lxxUm: 100, lxyUm: 20, thicknessNm: 5)
        g.devices = [.init(angleDeg: 30), .init(angleDeg: 60, lxxUm: 200), .init(angleDeg: 90, thicknessNm: nil)]
        g.defaults.thicknessNm = 5
        return ["S1": g]
    }

    @Test("A complete device and an RT make α/β possible, with the dimensions and where they came from")
    func ready() {
        let plan = ThreeOmegaStandardScalingPlan.make(
            sweeps: [Self.sweep(device: "30deg", temperature: 10), Self.sweep(device: "30deg", temperature: 20)],
            harmonic: 3, geometryBySample: Self.table(), rt: Self.rt
        )
        #expect(plan.isReady && plan.sweeps.count == 2 && plan.geometry.isComplete)
        #expect(plan.dimensions?.lxxUm?.origin == .sampleDefault)
    }

    @Test("Each missing piece is named and blocks α/β: geometry row, a dimension, RT; another harmonic only warns")
    func blockers() {
        let ok = [Self.sweep(device: "30deg", temperature: 10)]
        func plan(_ sweeps: [ThreeOmegaFieldSweepResult], harmonic: Int = 3, table: [String: SampleDeviceGeometry?]? = nil, rt: ThreeOmegaRTResult? = Self.rt) -> ThreeOmegaStandardScalingPlan {
            .make(sweeps: sweeps, harmonic: harmonic, geometryBySample: table ?? Self.table(), rt: rt)
        }
        #expect(plan(ok, rt: nil).blockers.contains { $0.contains("no RT") })
        let second = plan(ok, harmonic: 2)
        #expect(second.isReady && second.concerns.first?.contains("this run uses 2ω") == true)
        #expect(plan([Self.sweep(device: "45deg", temperature: 10)]).blockers.contains { $0.contains("no row") })
        #expect(plan(ok, table: ["S1": nil]).blockers.contains { $0.contains("no row") })
        #expect(plan([Self.sweep(device: nil, temperature: 10)]).blockers.contains { $0.contains("no device") })
        var noThickness = SampleDeviceGeometry()
        noThickness.defaults = .init(lxxUm: 1, lxyUm: 1, thicknessNm: nil)
        noThickness.devices = [.init(angleDeg: 30)]
        #expect(plan(ok, table: ["S1": noThickness]).blockers.contains { $0.contains("d of device 30deg") })
    }

    @Test("Several devices are analysed together; α/β is for the picked device only, with that device's sweeps")
    func severalDevices() {
        let one = Self.sweep(device: "30deg", temperature: 10)
        #expect(ThreeOmegaStandardScalingPlan.deviceChoices([one, Self.sweep(device: "30deg", temperature: 20)]).count == 1)
        for other in [
            Self.sweep(device: "60deg", temperature: 10),
            Self.sweep(device: "30deg", temperature: 20, sample: "S2"),
            Self.sweep(device: nil, temperature: 20),
        ] {
            let unpicked = ThreeOmegaStandardScalingPlan.make(sweeps: [one, other], harmonic: 3, geometryBySample: Self.table(), rt: Self.rt)
            #expect(unpicked.devices.count == 2 && unpicked.device == nil && unpicked.focusKey == nil && !unpicked.isReady)
            #expect(unpicked.blockers == [unpicked.blockers[0]] && unpicked.blockers[0].contains("one device at a time"))
        }
        let sixty = Self.sweep(device: "60deg", temperature: 10)
        let choices = ThreeOmegaStandardScalingPlan.deviceChoices([one, sixty])
        #expect(choices.map(\.name) == ["30deg", "60deg"])   // the test sweeps carry no Sample name
        for (choice, device) in zip(choices, ["30deg", "60deg"]) {
            let picked = ThreeOmegaStandardScalingPlan.make(
                sweeps: [one, sixty], harmonic: 3, geometryBySample: Self.table(), rt: Self.rt, focus: choice.key)
            #expect(picked.device == device && picked.focusKey == choice.key && picked.devices.count == 2)
            #expect(picked.sweeps.count == 1 && picked.sweeps[0].standardInput?.device == device, "only that device is fitted")
        }
        // The 60deg row has its own Lxx (200); the 30deg row inherits the Sample default (100).
        let sixtyPlan = ThreeOmegaStandardScalingPlan.make(
            sweeps: [one, sixty], harmonic: 3, geometryBySample: Self.table(), rt: Self.rt, focus: choices[1].key)
        #expect(sixtyPlan.geometry.lxx == 200)
    }

    @Test("Doubts never block: another device's RT, another Sample's RT and a doubtful sweep are shown and α/β is computed")
    func doubtsDoNotBlock() {
        func plan(rtSample: String = "S1") -> ThreeOmegaStandardScalingPlan {
            .make(
                sweeps: [Self.sweep(device: "60deg", temperature: 10, concern: "the current differs")], harmonic: 3,
                geometryBySample: Self.table(), rt: Self.rt, rtSampleUID: rtSample)
        }
        let same = plan()
        #expect(same.isReady && same.blockers.isEmpty)
        #expect(same.concerns == ["T=10 K: the current differs", "RT is from device 30deg, the sweeps are device 60deg"])
        // A borrowed RT (another Sample) is the user's choice: warned and computed, never refused.
        let borrowed = plan(rtSample: "S2")
        #expect(borrowed.isReady && borrowed.concerns.contains("the RT curve is from another Sample"))
    }
}

@Suite("P5b geometry declaration")
struct P5bGeometryDeclarationTests {
    @Test("a changed dimension changes the declaration; a missing table is stable")
    func declarationChanges() {
        var table = SampleDeviceGeometry()
        let none = SampleDeviceGeometry.declaration(nil, device: "30deg")
        #expect(none == SampleDeviceGeometry.declaration(nil, device: "30deg"))
        table.devices = [SampleDeviceGeometry.Device(angleDeg: 30, number: nil)]
        table.devices[0].lxxUm = 26
        let a = SampleDeviceGeometry.declaration(table, device: "30deg")
        table.devices[0].lxxUm = 27
        #expect(a != SampleDeviceGeometry.declaration(table, device: "30deg"))
        #expect(a != none)
    }
}
