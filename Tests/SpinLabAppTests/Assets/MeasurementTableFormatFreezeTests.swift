import Foundation
import SpinLabDomain
import Testing
@testable import SpinLabApp

// The standard table format `measurement_table_v1` is frozen (specs/07_MEASUREMENT_TABLE_FORMAT.md).
// A fixed sample of every codec version is encoded and compared with the record kept in
// `TestData/MeasurementTableFormat/codec-<N>/`. Stored Datasets live for years, so a codec version's
// record is never rewritten: a change to the encoding needs a new codec version with its own record,
// and every recorded version must still decode.
//
// To record a NEW codec version (never an existing one): run this suite with
// `SPINLAB_RECORD_MEASUREMENT_TABLE_FORMAT=1`; it writes only the records that do not exist yet.
@Suite("measurement_table_v1 format freeze")
struct MeasurementTableFormatFreezeTests {

    // MARK: Record location

    /// The records are read from the source tree (not the copied test bundle) on purpose: the
    /// checked-in files are the authority, and record mode must write next to them. A missing
    /// directory fails the suite (see `recordsArePresent`); nothing here is skipped.
    private static let recordRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestData/MeasurementTableFormat", isDirectory: true)

    private static func recordDirectory(_ version: Int) -> URL {
        recordRoot.appendingPathComponent("codec-\(version)", isDirectory: true)
    }

    /// Every codec version this app writes. Each needs a record.
    private static let writtenVersions = [MeasurementTableCodec.codecVersion, MeasurementTableCodec.mappedCodecVersion]

    private static let driftMessage = """
        The encoding of a recorded measurement_table_v1 codec version changed. Stored Datasets must \
        not drift: keep this version as it is, introduce a new codec version for the new encoding, \
        record it (SPINLAB_RECORD_MEASUREMENT_TABLE_FORMAT=1 writes only missing records) and update \
        specs/07_MEASUREMENT_TABLE_FORMAT.md.
        """

    // MARK: Tests

    @Test("the record directory is present in the checkout")
    func recordsArePresent() throws {
        var isDirectory: ObjCBool = false
        try #require(
            FileManager.default.fileExists(atPath: Self.recordRoot.path, isDirectory: &isDirectory) && isDirectory.boolValue,
            "format records not found at \(Self.recordRoot.path): run the tests from a full checkout"
        )
    }

    @Test("the format name is fixed")
    func formatName() {
        #expect(MeasurementTableCodec.format == "measurement_table_v1")
        #expect(MeasurementTableCodec.columnsFile == "columns.json")
        #expect(MeasurementTableCodec.valuesFile == "values.bin")
    }

    @Test("every codec version the app writes has a record")
    func everyWrittenVersionIsRecorded() throws {
        for version in Self.writtenVersions {
            try recordIfMissing(version)
            let directory = Self.recordDirectory(version)
            #expect(
                FileManager.default.fileExists(atPath: directory.appendingPathComponent(MeasurementTableCodec.columnsFile).path),
                "codec version \(version) has no record in \(directory.path)"
            )
        }
    }

    @Test("codec version 1 (faithful, unmapped) encodes exactly as recorded")
    func version1MatchesRecord() throws {
        try recordIfMissing(MeasurementTableCodec.codecVersion)
        let encoded = try MeasurementTableCodec.encode(Self.unmappedSample())
        try expectMatchesRecord(encoded, version: MeasurementTableCodec.codecVersion)
    }

    @Test("codec version 2 (mapped) encodes exactly as recorded")
    func version2MatchesRecord() throws {
        try recordIfMissing(MeasurementTableCodec.mappedCodecVersion)
        let encoded = try MeasurementTableCodec.encode(mapped: Self.mappedSample())
        try expectMatchesRecord(encoded, version: MeasurementTableCodec.mappedCodecVersion)
    }

    @Test("every recorded codec version still decodes and re-encodes losslessly")
    func everyRecordDecodes() throws {
        let entries = try FileManager.default.contentsOfDirectory(at: Self.recordRoot, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        // Only codec-<N>/ directories and vocabulary.json belong here; anything else is a mistake, not a record.
        var directories: [URL] = []
        for entry in entries {
            let isDirectory = try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            let name = entry.lastPathComponent
            if isDirectory, name.hasPrefix("codec-"), Int(name.dropFirst("codec-".count)) != nil {
                directories.append(entry)
            } else if !(name == Self.vocabularyFile.lastPathComponent && !isDirectory) {
                Issue.record("unexpected entry '\(name)' in the format record directory")
            }
        }
        #expect(Set(directories.map(\.lastPathComponent)).isSuperset(of: Self.writtenVersions.map { "codec-\($0)" }))
        for directory in directories {
            let files = try Self.readRecord(directory)
            let decoded = try VersionedMeasurementTableCodec().decode(files: files)
            let reencoded: StandardizedDatasetContent
            switch decoded {
            case let .legacyUnmapped(measurement): reencoded = try MeasurementTableCodec.encode(measurement)
            case let .standardized(dataset): reencoded = try MeasurementTableCodec.encode(mapped: dataset)
            }
            #expect(reencoded.format == MeasurementTableCodec.format)
            let byName = Dictionary(uniqueKeysWithValues: reencoded.files.map { ($0.name, $0.data) })
            #expect(try Self.canonicalJSON(byName[MeasurementTableCodec.columnsFile]!) ==
                    Self.canonicalJSON(files[MeasurementTableCodec.columnsFile]!),
                    "\(directory.lastPathComponent) does not survive decode → encode")
            #expect(byName[MeasurementTableCodec.valuesFile] == files[MeasurementTableCodec.valuesFile],
                    "\(directory.lastPathComponent) values.bin does not survive decode → encode")
        }
    }

    // MARK: Vocabulary (stored strings may be added, never renamed or removed)

    /// Every enumerated string the format stores, as the code knows it today. The exhaustive
    /// switches below stop compiling when a case is added; add the new case to the matching list in
    /// the returned dictionary too (both places), so it reaches the record.
    static func currentVocabulary() -> [String: [String]] {
        func sw(_ v: MeasurementFileFormat) -> String { switch v { case .zurichLVM, .ppmsDAT, .rsmText, .delimitedText: return v.rawValue } }
        func sw(_ v: SignalRole) -> String {
            switch v { case .sweepAxis, .longitudinal, .transverse, .reference, .excitation, .frequency, .auxiliary: return v.rawValue }
        }
        func sw(_ v: SignalComponent) -> String { switch v { case .x, .y, .r, .theta: return v.rawValue } }
        func sw(_ v: AmplitudeBasis) -> String { switch v { case .rms, .peak, .dc: return v.rawValue } }
        func sw(_ v: SignalValueOrigin) -> String { switch v { case .measured, .setpoint, .instrumentComputed: return v.rawValue } }
        func sw(_ v: MeasurementDeviceScope) -> String { switch v { case .channelScoped, .singleDevice: return v.rawValue } }
        func sw(_ v: ContextOrigin) -> String { switch v { case .rule, .manual, .fallback, .unknown: return v.rawValue } }
        func kind(_ v: HarmonicSpec) -> String {
            switch v { case .dc: return "dc"; case .order: return "order"; case .unknown: return "unknown"; case .unspecified: return "unspecified" }
        }
        let units: [PhysicalQuantityUnitTag] =
            MagneticFieldUnit.allCases.map { .magneticField($0) } + TemperatureUnit.allCases.map { .temperature($0) }
            + CurrentUnit.allCases.map { .current($0) } + ResistanceUnit.allCases.map { .resistance($0) }
            + VoltageUnit.allCases.map { .voltage($0) } + AngleUnit.allCases.map { .angle($0) }
            + FrequencyUnit.allCases.map { .frequency($0) } + [.undeclared, .raw("x")]
        return [
            "loaderFormat": [MeasurementFileFormat.zurichLVM, .ppmsDAT, .rsmText, .delimitedText].map(sw),
            "physicalQuantityID": PhysicalQuantityID.allCases.map(\.rawValue),
            "unit": units.map {
                let stored = MeasurementTableCodec.storedUnit($0)
                return stored.kind == "raw" ? "raw" : stored.kind + (stored.value.map { ":" + $0 } ?? "")
            },
            "signalRole": [SignalRole.sweepAxis, .longitudinal, .transverse, .reference, .excitation, .frequency, .auxiliary].map(sw),
            "signalComponent": [SignalComponent.x, .y, .r, .theta].map(sw),
            "amplitudeBasis": [AmplitudeBasis.rms, .peak, .dc].map(sw),
            "valueOrigin": [SignalValueOrigin.measured, .setpoint, .instrumentComputed].map(sw),
            "harmonicKind": [HarmonicSpec.dc, .order(1), .unknown, .unspecified].map(kind),
            "deviceScope": [MeasurementDeviceScope.channelScoped, .singleDevice].map(sw),
            "contextOrigin": [ContextOrigin.rule, .manual, .fallback, .unknown].map(sw),
        ]
    }

    private static let vocabularyFile = recordRoot.appendingPathComponent("vocabulary.json")

    @Test("stored vocabulary only grows: no recorded value is renamed or removed, every new value is recorded")
    func vocabularyOnlyGrows() throws {
        let current = Self.currentVocabulary()
        if ProcessInfo.processInfo.environment["SPINLAB_RECORD_MEASUREMENT_TABLE_FORMAT"] == "1",
           !FileManager.default.fileExists(atPath: Self.vocabularyFile.path) {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(current).write(to: Self.vocabularyFile)
        }
        let recorded = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: Self.vocabularyFile))
        #expect(Set(recorded.keys) == Set(current.keys), "vocabulary groups changed")
        for (group, values) in recorded {
            let now = Set(current[group] ?? [])
            for value in values {
                #expect(now.contains(value), "stored value '\(value)' (\(group)) was renamed or removed: existing Datasets would no longer read. \(Self.driftMessage)")
            }
            for value in now.subtracting(values) {
                Issue.record("new stored value '\(value)' (\(group)) is not in TestData/MeasurementTableFormat/vocabulary.json: append it there and to specs/07")
            }
        }
    }

    // MARK: Comparison

    private func expectMatchesRecord(_ encoded: StandardizedDatasetContent, version: Int) throws {
        let record = try Self.readRecord(Self.recordDirectory(version))
        #expect(encoded.format == MeasurementTableCodec.format)
        #expect(Set(encoded.files.map(\.name)) == Set(record.keys), "codec \(version): file set changed. \(Self.driftMessage)")
        for file in encoded.files {
            guard let recorded = record[file.name] else { continue }
            if file.name.hasSuffix(".json") {
                // JSON is compared as data (keys, types, values), not whitespace.
                #expect(try Self.canonicalJSON(file.data) == Self.canonicalJSON(recorded),
                        "codec \(version) \(file.name) differs from the record. \(Self.driftMessage)")
            } else {
                #expect(file.data == recorded, "codec \(version) \(file.name) differs from the record. \(Self.driftMessage)")
            }
        }
    }

    private static func canonicalJSON(_ data: Data) throws -> String {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        let canonical = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
        return String(decoding: canonical, as: UTF8.self)
    }

    private static func readRecord(_ directory: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for name in [MeasurementTableCodec.columnsFile, MeasurementTableCodec.valuesFile] {
            files[name] = try Data(contentsOf: directory.appendingPathComponent(name))
        }
        return files
    }

    /// Writes a record only for a version that has none. An existing record is never touched.
    private func recordIfMissing(_ version: Int) throws {
        guard ProcessInfo.processInfo.environment["SPINLAB_RECORD_MEASUREMENT_TABLE_FORMAT"] == "1" else { return }
        let directory = Self.recordDirectory(version)
        guard !FileManager.default.fileExists(atPath: directory.path) else { return }
        let content: StandardizedDatasetContent
        switch version {
        case MeasurementTableCodec.codecVersion: content = try MeasurementTableCodec.encode(Self.unmappedSample())
        case MeasurementTableCodec.mappedCodecVersion: content = try MeasurementTableCodec.encode(mapped: Self.mappedSample())
        default: Issue.record("no sample for codec version \(version)"); return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in content.files { try file.data.write(to: directory.appendingPathComponent(file.name)) }
    }

    // MARK: Fixed samples (never edit: they define the recorded bytes)

    /// Special values whose bit patterns must survive: NaN, ±0, ±∞, subnormal and extremes.
    private static let edgeValues: [Double] = [
        0, -0.0, 1, -1.5, .nan, .infinity, -.infinity, 1e-310, 1.7976931348623157e308, 2.2250738585072014e-308,
    ]

    private static func ramp(_ start: Double, _ step: Double) -> [Double] {
        (0..<edgeValues.count).map { start + Double($0) * step }
    }

    /// Codec version 1 stores only the unit families it was defined with.
    static func unmappedSample() -> LoadedMeasurement {
        let columns: [MeasurementColumn] = [
            MeasurementColumn(stableSourceKey: "col0", rawLabel: "Field (Oe)", sourceColumnIndex: 0,
                              values: ramp(-20000, 4000), sourceUnit: .magneticField(.oersted), physicalQuantityID: .externalMagneticField),
            MeasurementColumn(stableSourceKey: "col1", rawLabel: "B (T)", sourceColumnIndex: 1,
                              values: ramp(-2, 0.4), sourceUnit: .magneticField(.tesla)),
            MeasurementColumn(stableSourceKey: "col2", rawLabel: "B (mT)", sourceColumnIndex: 2,
                              values: ramp(-2000, 400), sourceUnit: .magneticField(.millitesla)),
            MeasurementColumn(stableSourceKey: "col3", rawLabel: "Temperature (K)", sourceColumnIndex: 3,
                              values: ramp(2, 30), sourceUnit: .temperature(.kelvin), physicalQuantityID: .temperature),
            MeasurementColumn(stableSourceKey: "col4", rawLabel: "T (C)", sourceColumnIndex: 4,
                              values: ramp(-271, 30), sourceUnit: .temperature(.celsius)),
            MeasurementColumn(stableSourceKey: "col5", rawLabel: "I (A)", sourceColumnIndex: 5,
                              values: ramp(0, 1e-4), sourceUnit: .current(.ampere), physicalQuantityID: .current,
                              instrumentChannelLabel: "Bridge 1"),
            MeasurementColumn(stableSourceKey: "col6", rawLabel: "I (mA)", sourceColumnIndex: 6,
                              values: ramp(0, 0.1), sourceUnit: .current(.milliampere)),
            MeasurementColumn(stableSourceKey: "col7", rawLabel: "I (uA)", sourceColumnIndex: 7,
                              values: ramp(0, 100), sourceUnit: .current(.microampere), instrumentChannelLabel: "Bridge 2"),
            MeasurementColumn(stableSourceKey: "col8", rawLabel: "Bridge 1 Resistance (Ohms)", sourceColumnIndex: 8,
                              values: edgeValues, sourceUnit: .raw("Ohms")),
            MeasurementColumn(stableSourceKey: "col9", rawLabel: nil, sourceColumnIndex: 9,
                              values: ramp(1, 1), sourceUnit: .undeclared),
        ]
        return LoadedMeasurement(
            sourceFilePath: "", format: .ppmsDAT, signals: columns, rowCount: edgeValues.count,
            diagnostics: [
                MeasurementDiagnostic(code: "malformedRow.tooFewFields", message: "row 3 has 9 fields", columnKey: "col9", rowIndex: 3),
                MeasurementDiagnostic(code: "loader.note", message: "header kept"),
            ],
            rawMetadata: MeasurementRawMetadata(
                rawHeaderText: "[Header]\nTITLE,frozen\n[Data]", firstColumnHeaderName: "Field (Oe)",
                declaredColumnNames: ["Field (Oe)", "B (T)", "B (mT)", "Temperature (K)", "T (C)", "I (A)", "I (mA)",
                                      "I (uA)", "Bridge 1 Resistance (Ohms)", ""],
                detectedDataColumnCount: 10, hasTableauMarker: false, extra: ["instrument": "PPMS", "ünïcode": "μΩ·cm"]
            )
        )
    }

    private static func semantics(
        _ quantity: PhysicalQuantityID, role: SignalRole?, harmonic: HarmonicSpec, component: SignalComponent? = nil,
        basis: AmplitudeBasis? = nil, origin: SignalValueOrigin, slot: String = measurementFileChannelID
    ) -> MeasurementColumnSemantics {
        MeasurementColumnSemantics(
            quantity: quantity, role: role, harmonic: harmonic, component: component, amplitudeBasis: basis,
            valueOrigin: origin, channelSlot: slot
        )
    }

    private static func mapped(
        _ index: Int, _ label: String?, unit: PhysicalQuantityUnitTag, source: PhysicalQuantityUnitTag?,
        _ semantics: MeasurementColumnSemantics?, channelLabel: String? = nil, values: [Double]? = nil
    ) -> SemanticDatasetColumn {
        SemanticDatasetColumn(
            stableSourceKey: "col\(index)", sourceColumnIndex: index, rawLabel: label, instrumentChannelLabel: channelLabel,
            values: values ?? ramp(Double(index), 0.5), valueUnit: unit, sourceUnit: source, semantics: semantics
        )
    }

    /// Codec version 2: every role, harmonic kind, component, amplitude basis, value origin and unit family.
    static func mappedSample() -> StandardizedTableDataset {
        let columns: [SemanticDatasetColumn] = [
            mapped(0, "Field", unit: .magneticField(.tesla), source: .magneticField(.oersted),
                   semantics(.externalMagneticField, role: .sweepAxis, harmonic: .unspecified, origin: .measured)),
            mapped(1, "target_temperature_k", unit: .temperature(.kelvin), source: .temperature(.kelvin),
                   semantics(.temperature, role: nil, harmonic: .unspecified, origin: .setpoint)),
            mapped(2, "angle_column", unit: .angle(.degree), source: .angle(.degree),
                   semantics(.deviceAngle, role: nil, harmonic: .unspecified, origin: .measured)),
            mapped(3, "f_ref", unit: .frequency(.hertz), source: .frequency(.hertz),
                   semantics(.frequency, role: .frequency, harmonic: .unspecified, origin: .measured)),
            mapped(4, "6221_current_rms_ma", unit: .current(.milliampere), source: .current(.milliampere),
                   semantics(.current, role: .excitation, harmonic: .order(1), basis: .rms, origin: .setpoint)),
            mapped(5, "Bridge 1 Resistance (Ohms)", unit: .resistance(.ohm), source: .resistance(.ohm),
                   semantics(.rxx, role: .longitudinal, harmonic: .dc, origin: .instrumentComputed, slot: "ch1"),
                   channelLabel: "Bridge 1"),
            mapped(6, "1st R_H", unit: .resistance(.ohm), source: .resistance(.kiloohm),
                   semantics(.rxy, role: .transverse, harmonic: .order(1), component: .x, origin: .instrumentComputed, slot: "ch1")),
            mapped(7, "sr830_10_y_v", unit: .voltage(.volt), source: .voltage(.millivolt),
                   semantics(.voltage, role: .transverse, harmonic: .order(3), component: .y, basis: .peak, origin: .measured)),
            mapped(8, "sr830_9_r_v", unit: .voltage(.volt), source: .voltage(.microvolt),
                   semantics(.voltage, role: .transverse, harmonic: .order(2), component: .r, basis: .rms, origin: .measured)),
            mapped(9, "sr830_10_theta_deg", unit: .angle(.degree), source: .angle(.radian),
                   semantics(.voltage, role: .transverse, harmonic: .order(3), component: .theta, origin: .measured)),
            mapped(10, "Ref V", unit: .voltage(.volt), source: .voltage(.nanovolt),
                   semantics(.voltage, role: .reference, harmonic: .unknown, origin: .measured)),
            mapped(11, "I dc", unit: .current(.milliampere), source: nil,
                   semantics(.current, role: .longitudinal, harmonic: .dc, basis: .dc, origin: .measured)),
            mapped(12, "temperature_k", unit: .temperature(.kelvin), source: .temperature(.celsius),
                   semantics(.temperature, role: .auxiliary, harmonic: .unspecified, origin: .measured), values: edgeValues),
            mapped(13, "sr830_8_lias", unit: .raw("flag"), source: .raw("flag"), nil),
            mapped(14, nil, unit: .undeclared, source: .undeclared, nil),
        ]
        return StandardizedTableDataset(
            loaderFormat: .delimitedText, rowCount: edgeValues.count, columns: columns,
            diagnostics: [MeasurementDiagnostic(code: "mapping.missingValuesKept", message: "'temperature' on file: 1 row(s) without a value are kept in place.", columnKey: "col12")],
            rawMetadata: MeasurementRawMetadata(
                rawHeaderText: nil, firstColumnHeaderName: "Field", declaredColumnNames: ["Field", "target_temperature_k"],
                detectedDataColumnCount: 15, hasTableauMarker: true, extra: [:]
            ),
            mappingProvenance: MappingProvenanceSnapshot(
                profileID: "frozen_profile", profileVersion: 3, profileContentHash: String(repeating: "ab", count: 32),
                profileSnapshotJSON: #"{"id":"frozen_profile","version":3}"#, contextDigest: String(repeating: "cd", count: 32),
                appliedAt: "2026-12-09T00:00:00Z"
            ),
            effectiveContext: EffectiveContextSnapshot(
                workflowID: "3w",
                conditions: [
                    "temperature": ContextConditionValue(value: "50K", origin: .rule),
                    "current": ContextConditionValue(value: "0.1mA", origin: .manual),
                    "device": ContextConditionValue(value: "30deg", origin: .fallback),
                    "field": ContextConditionValue(value: "", origin: .unknown),
                ],
                effectiveChannels: [EffectiveChannel(id: "ch1", role: "Rxx"), EffectiveChannel(id: "file")],
                deviceScope: .channelScoped
            )
        )
    }
}
