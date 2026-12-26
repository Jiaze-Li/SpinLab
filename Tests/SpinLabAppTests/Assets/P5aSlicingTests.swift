import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Task 11 P5a §4.2–4.3 — one CSV Source cut into Datasets by the shipped `threeomega_csv_sr830` profile.
/// The 64 column names are the real program's; every number is invented.
@Suite("3ω CSV slicing")
struct P5aSlicingTests {
    typealias P = P2a

    static let header = [
        "angle_index", "temperature_index", "target_angle_deg", "target_temperature_k", "elapsed_s", "loop", "point", "points_per_loop",
        "harmonic_pass", "target_field_oe", "measured_field_oe", "field_status", "temperature_k", "temperature_status", "rate_oe_s",
        "stable_s", "warmup_s", "first_point_windows", "6221_current_rms_ma", "6221_frequency_hz", "6221_compliance_v", "6221_output_on",
        "6221_measurement_condition",
        "sr830_8_x_v", "sr830_8_y_v", "sr830_8_r_v", "sr830_8_theta_deg", "sr830_8_frequency_hz", "sr830_8_lias", "sr830_8_reference_valid",
        "range_settle_s", "sr830_8_overload", "sr830_8_sensitivity_index",
        "sr830_9_x_v", "sr830_9_y_v", "sr830_9_r_v", "sr830_9_theta_deg", "sr830_9_frequency_hz", "sr830_9_lias", "sr830_9_reference_valid",
        "sr830_9_overload", "sr830_9_sensitivity_index",
        "sr830_10_x_v", "sr830_10_y_v", "sr830_10_r_v", "sr830_10_theta_deg", "sr830_10_frequency_hz", "sr830_10_lias",
        "sr830_10_reference_valid", "sr830_10_overload", "sr830_10_sensitivity_index",
        "acquisition_s", "acquisition_elapsed_s", "sample_count", "overloaded_sample_count", "measured_angle_deg",
        "sr830_8_harmonic", "sr830_9_harmonic", "sr830_10_harmonic",
        "sr830_8_time_constant_s", "sr830_9_time_constant_s", "sr830_10_time_constant_s", "effective_settle_s", "slowest_lockin_tc_s"
    ]

    static let fields = [-300.0, -150, 0, 150, 300, 0]

    struct Run {
        var temperature = "300"
        var pass = "0"
        var current = "0.1"
        var harmonics = ["1", "2", "3"]
        var fields = P5aSlicingTests.fields
        /// Replaces a cell for every row of this run.
        var overrides: [String: String] = [:]
    }

    /// One CRLF + BOM file in the real column order; instruments 8, 9, 10.
    static func csv(_ runs: [Run], dropColumn: String? = nil) -> Data {
        var lines = [header.filter { $0 != dropColumn }.joined(separator: ",")]
        for run in runs {
            for (row, field) in run.fields.enumerated() {
                let cells = header.filter { $0 != dropColumn }.map { name -> String in
                    if let value = run.overrides[name] { return value }
                    switch name {
                    case "target_angle_deg", "measured_angle_deg", "angle_index", "temperature_index": return "0"
                    case "target_temperature_k": return run.temperature
                    case "temperature_k": return run.temperature + ".01"
                    case "loop": return "1"
                    case "point": return String(row)
                    case "points_per_loop": return String(run.fields.count)
                    case "harmonic_pass": return run.pass
                    case "target_field_oe", "measured_field_oe": return String(field)
                    case "field_status", "temperature_status": return "stable"
                    case "6221_measurement_condition": return "ON / sine setpoint 0.1 mA RMS / 317.3 Hz"
                    case "6221_output_on": return "True"
                    case "6221_current_rms_ma": return run.current
                    case "6221_frequency_hz": return "317.3"
                    case "sr830_8_harmonic": return run.harmonics[0]
                    case "sr830_9_harmonic": return run.harmonics[1]
                    case "sr830_10_harmonic": return run.harmonics[2]
                    case let n where n.hasPrefix("sr830_8_x_v"): return String(1e-3 * (Double(run.harmonics[0]) ?? 1) + Double(row) * 1e-6)
                    case let n where n.hasPrefix("sr830_9_x_v"): return String(2e-3 * (Double(run.harmonics[1]) ?? 1) + Double(row) * 1e-6)
                    case let n where n.hasPrefix("sr830_10_x_v"): return String(3e-3 * (Double(run.harmonics[2]) ?? 1) + Double(row) * 1e-6)
                    default: return "1.5"
                    }
                }
                lines.append(cells.joined(separator: ","))
            }
        }
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data((lines.joined(separator: "\r\n") + "\r\n").utf8))
        return data
    }

    static func env() throws -> P2a.Env {
        let e = try P2a.makeEnv(enabled: ["3w"])
        try P2a.writeBook(e, RTFixtures.defaultBookText())
        return e
    }

    static func standardize(_ e: P2a.Env, _ bytes: Data, name: String = "PPMS_20261029_132550.csv", op: String = UUID().uuidString) throws -> (source: String, result: StandardizationResult) {
        let source = try P2a.ingest(e, name: name, bytes: bytes, workflow: "3w", channels: nil)
        let result = try P2a.standardize(e, source, name: name, op: op, adapter: DelimitedTextStandardizationAdapter())
        return (source, result)
    }

    static func sliceKeys(_ e: P2a.Env) throws -> [String] {
        let db = try #require(try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false))
        return try db.query("SELECT slice_key FROM asset_dependencies WHERE dependency_kind = 'dataset_source' ORDER BY rowid;")
            .compactMap { $0.string("slice_key") }
    }

    private func refusalCode(_ result: StandardizationResult) -> String? {
        if case let .notStandardized(code, _) = result { return code }
        return nil
    }

    @Test("An optional range wait preserves both temperature slices and all harmonics; unrecognized fields still fail")
    func rangeWaitIsAuxiliary() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let input = Self.csv([Run(temperature: "20"), Run(temperature: "60")])
        func adding(_ header: String) -> Data {
            let lines = String(decoding: input, as: UTF8.self).components(separatedBy: "\r\n")
            let updated = lines.enumerated().map { index, line in
                line.isEmpty ? line : line + "," + (index == 0 ? header : "0.25")
            }
            return Data(updated.joined(separator: "\r\n").utf8)
        }
        let (_, accepted) = try Self.standardize(e, adding("range_wait_s"))
        #expect(accepted.datasetIDs.count == 2)
        for id in accepted.datasetIDs {
            let resolved = try P.resolve(e, id)
            #expect(try ThreeOmegaStandardReader.availableHarmonics(resolved) == [1, 2, 3])
        }
        let (_, refused) = try Self.standardize(e, adding("unmapped_timing"), name: "other.csv")
        #expect(refusalCode(refused) == "undeclared_columns")
    }

    @Test("Three temperatures become three Datasets in file order, each with every lock-in and the original values")
    func threeDatasets() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let runs = ["300", "200", "100"].map { Run(temperature: $0, current: "0.10") }
        let (_, result) = try Self.standardize(e, Self.csv(runs))
        let ids = result.datasetIDs
        #expect(ids.count == 3)
        #expect(try Self.sliceKeys(e) == ["300", "200", "100"].map {
            "target_temperature_k=\($0)|target_angle_deg=0|6221_current_rms_ma=0.10|6221_frequency_hz=317.3|harmonic_pass=0"
        })
        for (index, id) in ids.enumerated() {
            let resolved = try P.resolve(e, id)
            for (harmonic, base) in [(1, 1e-3), (2, 4e-3), (3, 9e-3)] {
                let column = try resolved.requireUniqueColumn(SemanticColumnQuery(
                    quantity: .voltage, role: .transverse, harmonic: .order(harmonic), component: .x
                ))
                #expect(column.values.count == Self.fields.count)
                #expect(abs(column.values[0] - base) < 1e-12)
            }
            let temperature = try resolved.requireUniqueColumn(SemanticColumnQuery(quantity: .temperature, valueOrigin: .setpoint))
            #expect(temperature.values.allSatisfy { $0 == [300.0, 200, 100][index] })
            let field = try resolved.requireUniqueColumn(SemanticColumnQuery(quantity: .externalMagneticField, role: .sweepAxis))
            #expect(abs(field.values[0] - (-300 * 1e-4)) < 1e-12)   // Oe → T
        }
    }

    @Test("Text columns stay in the Source and are listed; booleans are stored as 1/0")
    func textAndBooleanColumns() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let (_, result) = try Self.standardize(e, Self.csv([Run()]))
        let table = try P.resolve(e, try #require(result.datasetIDs.first)).table
        guard case let .standardized(dataset) = table else { Issue.record("not mapped"); return }
        let listed = dataset.diagnostics.filter { $0.code == DelimitedTextLoader.textColumnDiagnostic }.count
        #expect(listed == 3)  // field_status, temperature_status, 6221_measurement_condition
        #expect(dataset.columns.count == Self.header.count - 3)
        let output = try #require(dataset.columns.first { $0.rawLabel == "6221_output_on" })
        #expect(output.values.allSatisfy { $0 == 1 } && output.valueUnit == .raw("boolean") && output.semantics == nil)
    }

    @Test("Empty and nan cells are kept as missing values with a diagnostic of the run they sit in")
    func missingCells() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let runs = [Run(temperature: "300"), Run(temperature: "200", overrides: ["sr830_9_y_v": "nan"])]
        let (_, result) = try Self.standardize(e, Self.csv(runs))
        #expect(result.datasetIDs.count == 2)
        let first = try P.resolve(e, result.datasetIDs[0]).table
        let second = try P.resolve(e, result.datasetIDs[1]).table
        func cellNotes(_ table: DecodedMeasurementTable) -> Int {
            guard case let .standardized(d) = table else { return -1 }
            return d.diagnostics.filter { $0.code == DelimitedTextLoader.nonNumericCellDiagnostic }.count
        }
        #expect(cellNotes(first) == 0)
        #expect(cellNotes(second) == Self.fields.count)
    }

    @Test("A harmonic that changes inside a run, is missing, or is fractional marks that lock-in unknown with a diagnostic")
    func harmonicInconsistent() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        var bytes = String(decoding: Self.csv([Run()]), as: UTF8.self).components(separatedBy: "\r\n")
        // Change the 8th instrument's harmonic in the last row of the run.
        let index = Self.header.firstIndex(of: "sr830_8_harmonic")!
        var cells = bytes[Self.fields.count].components(separatedBy: ",")
        cells[index] = "5"
        bytes[Self.fields.count] = cells.joined(separator: ",")
        let (_, result) = try Self.standardize(e, Data(bytes.joined(separator: "\r\n").utf8))
        let changedID = try #require(result.datasetIDs.first)
        guard case let .standardized(changedDS) = try P.resolve(e, changedID).table else { Issue.record("not mapped"); return }
        #expect(changedDS.columns.first { $0.rawLabel == "sr830_8_x_v" }?.semantics?.harmonic == .unknown)
        #expect(changedDS.columns.first { $0.rawLabel == "sr830_9_x_v" }?.semantics?.harmonic == .order(2))
        #expect(changedDS.columns.first { $0.rawLabel == "sr830_10_x_v" }?.semantics?.harmonic == .order(3))
        #expect(changedDS.diagnostics.contains { $0.code == "mapping.harmonicNotConstant" })

        let (_, missing) = try Self.standardize(e, Self.csv([Run()], dropColumn: "sr830_9_harmonic"), name: "other.csv")
        let missingID = try #require(missing.datasetIDs.first)
        guard case let .standardized(missingDS) = try P.resolve(e, missingID).table else { Issue.record("not mapped"); return }
        #expect(missingDS.columns.first { $0.rawLabel == "sr830_9_x_v" }?.semantics?.harmonic == .unknown)
        #expect(missingDS.columns.first { $0.rawLabel == "sr830_8_x_v" }?.semantics?.harmonic == .order(1))
        #expect(missingDS.diagnostics.contains { $0.code == "mapping.harmonicNotConstant" })

        let (_, fractional) = try Self.standardize(e, Self.csv([Run(harmonics: ["1", "2.5", "3"])]), name: "third.csv")
        let fractionalID = try #require(fractional.datasetIDs.first)
        guard case let .standardized(fractionalDS) = try P.resolve(e, fractionalID).table else { Issue.record("not mapped"); return }
        #expect(fractionalDS.columns.first { $0.rawLabel == "sr830_9_x_v" }?.semantics?.harmonic == .unknown)
        #expect(fractionalDS.columns.first { $0.rawLabel == "sr830_10_x_v" }?.semantics?.harmonic == .order(3))
        #expect(fractionalDS.diagnostics.contains { $0.code == "mapping.harmonicNotConstant" })
    }

    @Test("Two harmonic passes at one temperature are two Datasets, each with its own harmonics")
    func harmonicPassesSplit() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let runs = [Run(pass: "0", harmonics: ["1", "2", "3"]), Run(pass: "1", harmonics: ["1", "4", "5"])]
        let (_, result) = try Self.standardize(e, Self.csv(runs))
        #expect(result.datasetIDs.count == 2)
        let second = try P.resolve(e, result.datasetIDs[1])
        #expect(try second.requireUniqueColumn(SemanticColumnQuery(quantity: .voltage, role: .transverse, harmonic: .order(5), component: .x)).values.count == 6)
        #expect(throws: (any Error).self) {
            try second.requireUniqueColumn(SemanticColumnQuery(quantity: .voltage, role: .transverse, harmonic: .order(2), component: .x))
        }
    }

    @Test("A condition that comes back later splits with a #2 suffix; a file whose field does not sweep is refused")
    func notContiguousAndNotASweep() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let back = [Run(temperature: "300"), Run(temperature: "200"), Run(temperature: "300")]
        let (_, again) = try Self.standardize(e, Self.csv(back))
        #expect(again.datasetIDs.count == 3)
        let keys = try Self.sliceKeys(e)
        #expect(keys.count == 3 && keys[2].hasSuffix("#2"))

        let e2 = try Self.env(); defer { P.cleanup(e2) }
        // A temperature sweep at one field, one row per temperature (points_per_loop matches row count).
        let rows = ["300", "250", "200", "150", "100", "50"].map { Run(temperature: $0, fields: [100]) }
        let (_, notSweep) = try Self.standardize(e2, Self.csv(rows), name: "tsweep.csv")
        #expect(refusalCode(notSweep) == "not_a_field_sweep")
        // A 2-row run declaring points_per_loop=2 fails field-sweep validation (interrupted runs with fewer rows than points_per_loop are covered in Layer1ObjectiveConversionTests).
        let (_, short) = try Self.standardize(e2, Self.csv([Run(temperature: "300"), Run(temperature: "200", fields: [0, 100])]), name: "cut.csv")
        #expect(refusalCode(short) == "not_a_field_sweep")
        #expect(try P.count(e2, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == 0)
    }

    @Test("A missing required signal in one run leaves no Dataset at all")
    func noPartialSource() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let runs = [Run(temperature: "300"), Run(temperature: "200", overrides: ["sr830_8_x_v": "nan", "sr830_9_x_v": "nan", "sr830_10_x_v": "nan"])]
        let (_, result) = try Self.standardize(e, Self.csv(runs))
        #expect(refusalCode(result) == "missing_required_signal")
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == 0)
    }

    @Test("Standardizing the same Source again keeps the Datasets; a run is named by the file's own cell text")
    func identityIsStable() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let (source, first) = try Self.standardize(e, Self.csv([Run(temperature: "300"), Run(temperature: "200")]))
        let second = try P.standardize(e, source, name: "PPMS_20261029_132550.csv", adapter: DelimitedTextStandardizationAdapter())
        #expect(second.datasetIDs == first.datasetIDs)
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == 2)
    }

    @Test("A zero-byte file never becomes a Source; header-only, duplicate-name and ragged files are refused and the Source is kept")
    func unreadableFiles() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        #expect(throws: LibraryAssetError.self) { try P.ingest(e, name: "zero.csv", bytes: Data(), workflow: "3w", channels: nil) }
        let (headerOnly, noRows) = try Self.standardize(e, Self.csv([]), name: "header.csv")
        #expect(refusalCode(noRows) == "no_data_rows")
        _ = try e.service.readSource(sourceID: headerOnly, rootURL: e.root)
        let (_, duplicate) = try Self.standardize(e, Data("a,a\n1,2\n".utf8), name: "dup.csv")
        #expect(refusalCode(duplicate) == "parse_error")
        let (_, ragged) = try Self.standardize(e, Data("a,b\n1,2\n3\n".utf8), name: "ragged.csv")
        #expect(refusalCode(ragged) == "mapping_missing")
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == 0)
    }

    @Test("Nested 123w PPMS/details layout deduplicates slim CSV, reads ancestor sample/device/workflow, and reads swapped harmonics")
    func nested123wDetailsLayoutAndSwappedHarmonics() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "p5a_nested_\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let runDir = tmp.appending(path: "PN901_SUB_30deg_123w/PPMS_20261215_120000", directoryHint: .isDirectory)
        let detailsDir = runDir.appending(path: "details", directoryHint: .isDirectory)
        let rootOnlyDir = tmp.appending(path: "PN901_SUB_0deg_123w/PPMS_20261215_100000", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: detailsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootOnlyDir, withIntermediateDirectories: true)

        let slimURL = runDir.appending(path: "PPMS_20261215_120000.csv")
        let fullURL = detailsDir.appending(path: "PPMS_20261215_120000_full.csv")
        let rootFullURL = rootOnlyDir.appending(path: "PPMS_20261215_100000.csv")
        try Data("stub".utf8).write(to: slimURL)
        try Data("stub".utf8).write(to: fullURL)
        try Data("stub".utf8).write(to: rootFullURL)

        let kept = InboxImportFilterService.droppingSlimCopiesOfFullExports([slimURL, fullURL, rootFullURL])
        #expect(kept.map(\.lastPathComponent).sorted() == ["PPMS_20261215_100000.csv", "PPMS_20261215_120000_full.csv"])

        // Ancestor folder across details/PPMS_... provides sample, device crystal orientation (30deg), and 123w -> 3w.
        let parsed = withBundledRules { provider in
            FilenameRuleParser(ruleSet: provider.ruleSet()).parse(from: fullURL)
        }
        #expect(parsed.folderDerivedSampleKeys.contains("PN901"))
        #expect(parsed.typedConditions["device"] == .text("30deg"))
        #expect(parsed.workflowID?.lowercased() == "3w")

        // Swapped lock-in harmonic order (8=1ω, 9=3ω, 10=2ω) with optional range_wait_s and rotator target_angle_deg=0.
        let e = try Self.env(); defer { P.cleanup(e) }
        let bytes = P5bThreeOmegaStandardReadTests.csv(
            P5bThreeOmegaStandardReadTests.fieldsOe(steps: 12),
            harmonics: ["1", "3", "2"],
            temperature: "70"
        )
        let resolved = try P5bThreeOmegaStandardReadTests.dataset(
            e, csv: bytes, conditions: P5bThreeOmegaStandardReadTests.conditions(device: "30deg", temperature: "70")
        )
        let read2 = try ThreeOmegaStandardReader().read(resolved, harmonic: 2)
        let read3 = try ThreeOmegaStandardReader().read(resolved, harmonic: 3)
        #expect(read2.input.harmonic == 2 && read3.input.harmonic == 3)
        #expect(read2.signals.device == "30deg")
        #expect(read2.signals.frequencyHz != nil)
    }
}
