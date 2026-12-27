import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("Stage 3 input semantics correctness (#924, PPMS Resistivity, multi-harmonic CSV)")
struct InputSemanticsCorrectnessTests {

    // MARK: - Helpers

    private func makeLoaded(
        format: MeasurementFileFormat,
        columns: [(label: String, unit: PhysicalQuantityUnitTag, values: [Double])]
    ) -> LoadedMeasurement {
        let rowCount = columns.first?.values.count ?? 0
        let signals = columns.enumerated().map { idx, col in
            MeasurementColumn(
                stableSourceKey: "col_\(idx)",
                rawLabel: col.label,
                sourceColumnIndex: idx,
                values: col.values,
                sourceUnit: col.unit
            )
        }
        return LoadedMeasurement(
            sourceFilePath: "/tmp/test.dat",
            format: format,
            signals: signals,
            rowCount: rowCount,
            diagnostics: [],
            rawMetadata: MeasurementRawMetadata(declaredColumnNames: columns.map(\.label))
        )
    }

    private func makeStandardizedDataset(
        format: MeasurementFileFormat = .zurichLVM,
        columns: [SemanticDatasetColumn],
        conditions: [String: ContextConditionValue] = [:]
    ) -> ResolvedMeasurement {
        let rowCount = columns.first?.values.count ?? 0
        let provenance = MappingProvenanceSnapshot(
            profileID: "test_profile",
            profileVersion: 1,
            profileContentHash: "test_hash",
            profileSnapshotJSON: "{}",
            contextDigest: "test_ctx",
            appliedAt: "2026-12-27T00:00:00Z"
        )
        let context = EffectiveContextSnapshot(
            workflowID: WorkflowKey.threeOmega.rawValue,
            conditions: conditions,
            effectiveChannels: nil,
            deviceScope: .singleDevice
        )
        let dataset = StandardizedTableDataset(
            loaderFormat: format,
            rowCount: rowCount,
            columns: columns,
            diagnostics: [],
            rawMetadata: MeasurementRawMetadata(declaredColumnNames: columns.map { $0.rawLabel ?? "" }),
            mappingProvenance: provenance,
            effectiveContext: context
        )
        let identity = ResolvedMeasurementIdentity(
            datasetID: "ds_test",
            revision: 1,
            sourceID: "src_test",
            sampleUID: "smp_test",
            originalFileName: "test.lvm"
        )
        return ResolvedMeasurement(
            table: .standardized(dataset),
            identity: identity,
            workflowID: WorkflowKey.threeOmega.rawValue,
            conditions: conditions.mapValues(\.value),
            effectiveChannels: nil,
            isSampleTrashed: false,
            sourceAvailability: .available
        )
    }

    private func semCol(
        _ index: Int,
        label: String,
        unit: PhysicalQuantityUnitTag,
        values: [Double],
        semantics: MeasurementColumnSemantics?
    ) -> SemanticDatasetColumn {
        SemanticDatasetColumn(
            stableSourceKey: "col_\(index)",
            sourceColumnIndex: index,
            rawLabel: label,
            instrumentChannelLabel: nil,
            values: values,
            valueUnit: unit,
            sourceUnit: unit,
            semantics: semantics
        )
    }

    private func standardThreeOmegaColumns(extra: [SemanticDatasetColumn] = []) -> [SemanticDatasetColumn] {
        let H = [1.0, 0.5, 0.0, -0.5, -1.0, -0.5, 0.0, 0.5, 1.0]
        let n = H.count
        var cols: [SemanticDatasetColumn] = [
            semCol(0, label: "Field", unit: .magneticField(.tesla), values: H,
                   semantics: .init(quantity: .externalMagneticField, role: .sweepAxis, harmonic: .unspecified, valueOrigin: .measured, channelSlot: "file")),
            semCol(1, label: "1st X", unit: .voltage(.volt), values: H.map { $0 * 1e-3 },
                   semantics: .init(quantity: .voltage, role: .transverse, harmonic: .order(1), component: .x, amplitudeBasis: .rms, valueOrigin: .measured, channelSlot: "file")),
            semCol(2, label: "3rd X", unit: .voltage(.volt), values: H.map { $0 * 1e-5 },
                   semantics: .init(quantity: .voltage, role: .transverse, harmonic: .order(3), component: .x, amplitudeBasis: .rms, valueOrigin: .measured, channelSlot: "file")),
            semCol(3, label: "I_exc", unit: .current(.milliampere), values: Array(repeating: 1.0, count: n),
                   semantics: .init(quantity: .current, role: .excitation, harmonic: .order(1), amplitudeBasis: .rms, valueOrigin: .measured, channelSlot: "file")),
        ]
        cols.append(contentsOf: extra)
        return cols
    }

    // MARK: - 1. PPMS Resistance vs Resistivity

    @Test("RawPlotTable never treats PPMS Resistivity as Resistance (Ω)")
    func ppmsResistivityNotFallbackToResistance() throws {
        let fields = [-1.0, 0.0, 1.0, 0.0, -1.0]
        let loaded = makeLoaded(format: .ppmsDAT, columns: [
            ("Magnetic Field (Oe)", .magneticField(.oersted), fields.map { $0 * 1e4 }),
            ("Temperature (K)", .temperature(.kelvin), Array(repeating: 50.0, count: 5)),
            ("Sample Position (deg)", .angle(.degree), Array(repeating: 0.0, count: 5)),
            ("Bridge 1 Resistivity (Ohm-cm)", .raw("Ohm-cm"), [1.2, 1.0, 1.2, 1.0, 1.2]),
        ])
        let table = try RawPlotTable(.legacyUnmapped(loaded), channels: nil)
        #expect(table.signals.isEmpty, "Resistivity must not be emitted as Resistance Ω, got \(table.signals.map(\.name))")
    }

    // MARK: - 2. Multi-harmonic SR830 CSV

    @Test("Multi-harmonic SR830 CSV keeps per-segment harmonic labels from file")
    func multiHarmonicCSVPerSegment() throws {
        let h1 = [1.0, 0.5, 0.0, -0.5, -1.0]
        let h2 = [1.0, 0.5, 0.0, -0.5, -1.0]
        let loaded = makeLoaded(format: .delimitedText, columns: [
            ("measured_field_oe", .magneticField(.oersted), (h1 + h2).map { $0 * 1e4 }),
            ("temperature_k", .temperature(.kelvin), Array(repeating: 50.0, count: 10)),
            ("harmonic_pass", .raw("pass"), [1, 1, 1, 1, 1, 2, 2, 2, 2, 2]),
            ("sr830_9_harmonic", .raw("harmonic"), [1, 1, 1, 1, 1, 3, 3, 3, 3, 3]),
            ("sr830_9_x_v", .voltage(.volt), (h1 + h2).map { $0 * 1e-3 }),
        ])
        let table = try RawPlotTable(.legacyUnmapped(loaded), channels: nil)
        let built = RawPlotFigures.build(table, context: .init(sampleName: "S1", workflowID: "3w"))
        #expect(built.figures.count == 2)
        let harmonics = built.figures.map { ($0.segment, $0.harmonic, $0.harmonicOrigin) }
        #expect(harmonics.count == 2)
        #expect(harmonics[0].0 == 1 && harmonics[0].1 == 1 && harmonics[0].2 == "file")
        #expect(harmonics[1].0 == 2 && harmonics[1].1 == 3 && harmonics[1].2 == "file")
    }

    @Test("Mixed harmonic values within a single SR830 CSV segment stay unknown")
    func mixedHarmonicWithinSegmentStaysUnknown() throws {
        let fields = [1.0, 0.5, 0.0, -0.5, -1.0]
        let loaded = makeLoaded(format: .delimitedText, columns: [
            ("measured_field_oe", .magneticField(.oersted), fields.map { $0 * 1e4 }),
            ("temperature_k", .temperature(.kelvin), Array(repeating: 50.0, count: 5)),
            ("harmonic_pass", .raw("pass"), [1, 1, 1, 1, 1]),
            ("sr830_9_harmonic", .raw("harmonic"), [1, 3, 1, 3, 1]),
            ("sr830_9_x_v", .voltage(.volt), fields.map { $0 * 1e-3 }),
        ])
        let table = try RawPlotTable(.legacyUnmapped(loaded), channels: nil)
        let built = RawPlotFigures.build(table, context: .init(sampleName: "S1", workflowID: "3w"))
        #expect(built.figures.count == 1)
        #expect(built.figures[0].harmonic == nil)
        #expect(built.figures[0].harmonicOrigin == nil)
    }

    // MARK: - 3. #924 Duplicate semantic columns & coexisting setpoint+measured temperature

    @Test("Coexisting setpoint and measured temperature succeeds using setpoint")
    func coexistingSetpointAndMeasuredTemperature() throws {
        let n = 9
        let resolved = makeStandardizedDataset(columns: standardThreeOmegaColumns(extra: [
            semCol(4, label: "T_set", unit: .temperature(.kelvin), values: Array(repeating: 50.0, count: n),
                   semantics: .init(quantity: .temperature, harmonic: .unspecified, valueOrigin: .setpoint, channelSlot: "file")),
            semCol(5, label: "T_meas", unit: .temperature(.kelvin), values: Array(repeating: 50.2, count: n),
                   semantics: .init(quantity: .temperature, harmonic: .unspecified, valueOrigin: .measured, channelSlot: "file")),
        ]))
        let t = try ThreeOmegaStandardReader.temperature(resolved)
        #expect(t == 50.0)
    }

    @Test("Duplicate setpoint temperature, measured temperature, hall, current, or frequency columns are rejected")
    func duplicateSemanticColumnsRejected() throws {
        let n = 9
        let dupSetpoint = makeStandardizedDataset(columns: standardThreeOmegaColumns(extra: [
            semCol(4, label: "T_set1", unit: .temperature(.kelvin), values: Array(repeating: 50.0, count: n),
                   semantics: .init(quantity: .temperature, harmonic: .unspecified, valueOrigin: .setpoint, channelSlot: "file")),
            semCol(5, label: "T_set2", unit: .temperature(.kelvin), values: Array(repeating: 51.0, count: n),
                   semantics: .init(quantity: .temperature, harmonic: .unspecified, valueOrigin: .setpoint, channelSlot: "file")),
        ]))
        #expect(throws: (any Error).self) { _ = try ThreeOmegaStandardReader.temperature(dupSetpoint) }

        let dupMeasured = makeStandardizedDataset(columns: standardThreeOmegaColumns(extra: [
            semCol(4, label: "T_m1", unit: .temperature(.kelvin), values: Array(repeating: 50.0, count: n),
                   semantics: .init(quantity: .temperature, harmonic: .unspecified, valueOrigin: .measured, channelSlot: "file")),
            semCol(5, label: "T_m2", unit: .temperature(.kelvin), values: Array(repeating: 51.0, count: n),
                   semantics: .init(quantity: .temperature, harmonic: .unspecified, valueOrigin: .measured, channelSlot: "file")),
        ]))
        #expect(throws: (any Error).self) { _ = try ThreeOmegaStandardReader.temperature(dupMeasured) }

        let dupHall = makeStandardizedDataset(columns: standardThreeOmegaColumns(extra: [
            semCol(4, label: "T_set", unit: .temperature(.kelvin), values: Array(repeating: 50.0, count: n),
                   semantics: .init(quantity: .temperature, harmonic: .unspecified, valueOrigin: .setpoint, channelSlot: "file")),
            semCol(5, label: "Rxy1", unit: .resistance(.ohm), values: Array(repeating: 1.0, count: n),
                   semantics: .init(quantity: .rxy, role: .transverse, harmonic: .order(1), valueOrigin: .instrumentComputed, channelSlot: "file")),
            semCol(6, label: "Rxy2", unit: .resistance(.ohm), values: Array(repeating: 2.0, count: n),
                   semantics: .init(quantity: .rxy, role: .transverse, harmonic: .order(1), valueOrigin: .instrumentComputed, channelSlot: "file")),
        ]))
        #expect(throws: (any Error).self) { _ = try ThreeOmegaStandardReader().read(dupHall, harmonic: 3) }

        let dupCurrent = makeStandardizedDataset(columns: standardThreeOmegaColumns(extra: [
            semCol(4, label: "I_exc2", unit: .current(.milliampere), values: Array(repeating: 2.0, count: n),
                   semantics: .init(quantity: .current, role: .excitation, harmonic: .order(1), amplitudeBasis: .rms, valueOrigin: .measured, channelSlot: "file")),
        ]))
        #expect(throws: (any Error).self) { _ = try ThreeOmegaStandardReader.excitationRmsAmpere(dupCurrent) }

        let dupFreq = makeStandardizedDataset(columns: standardThreeOmegaColumns(extra: [
            semCol(4, label: "f1", unit: .frequency(.hertz), values: Array(repeating: 13.7, count: n),
                   semantics: .init(quantity: .frequency, harmonic: .unspecified, valueOrigin: .measured, channelSlot: "file")),
            semCol(5, label: "f2", unit: .frequency(.hertz), values: Array(repeating: 137.0, count: n),
                   semantics: .init(quantity: .frequency, harmonic: .unspecified, valueOrigin: .measured, channelSlot: "file")),
        ]))
        #expect(throws: (any Error).self) { _ = try ThreeOmegaStandardReader.excitationFrequencyHz(dupFreq) }
    }

    // MARK: - 4. Cross-path LVM I_rms parity (RMS & Peak)

    @Test("RawPlotTable and ThreeOmegaStandardReader agree on LVM I_rms for both RMS and Peak excitation")
    func lvmIrmsParity() throws {
        for basis in [AmplitudeBasis.rms, .peak] {
            let H = [1.0, 0.5, 0.0, -0.5, -1.0]
            let n = H.count
            let cols: [SemanticDatasetColumn] = [
                semCol(0, label: "Field (Oe)", unit: .magneticField(.tesla), values: H,
                       semantics: .init(quantity: .externalMagneticField, role: .sweepAxis, harmonic: .unspecified, valueOrigin: .measured, channelSlot: "file")),
                semCol(1, label: "1st X", unit: .voltage(.volt), values: H.map { $0 * 1e-3 },
                       semantics: .init(quantity: .voltage, role: .transverse, harmonic: .order(1), component: .x, amplitudeBasis: basis, valueOrigin: .measured, channelSlot: "file")),
                semCol(2, label: "3rd X", unit: .voltage(.volt), values: H.map { $0 * 1e-5 },
                       semantics: .init(quantity: .voltage, role: .transverse, harmonic: .order(3), component: .x, amplitudeBasis: basis, valueOrigin: .measured, channelSlot: "file")),
                semCol(3, label: "I_exc", unit: .current(.milliampere), values: Array(repeating: 2.0, count: n),
                       semantics: .init(quantity: .current, role: .excitation, harmonic: .order(1), amplitudeBasis: basis, valueOrigin: .measured, channelSlot: "file")),
            ]
            let resolved = makeStandardizedDataset(format: .zurichLVM, columns: cols)
            let readerMA = try ThreeOmegaStandardReader.excitationRmsAmpere(resolved) * 1e3
            let rawTable = try RawPlotTable(resolved.table, channels: nil)
            let rawMA = try #require(rawTable.held[.current]?.first)
            #expect(abs(readerMA - rawMA) < 1e-12, "basis=\(basis): reader=\(readerMA) mA vs raw=\(rawMA) mA")
        }
    }

    // MARK: - 5. #924 ThreeOmegaReadOnlyAnalysis.plan reports corrupted non-3ω Dataset as failed

    @Test("ThreeOmegaReadOnlyAnalysis.plan reports corrupted non-3ω Dataset as failed instead of dropping it (#924)")
    func readOnlyAnalysisReportsCorruptNonThreeOmegaDataset() throws {
        typealias R = P5bThreeOmegaStandardReadTests
        let e = try R.env()
        defer { R.P.cleanup(e) }
        let m = try R.dataset(e, csv: ThreeOmegaReadOnlyAnalysisTests.csv(), conditions: R.conditions())
        let db = try #require(try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false))
        _ = try db.execute("UPDATE source_context SET workflow_id = ? WHERE source_id = ?;", [.text("RT"), .text(m.identity.sourceID)])
        let valuesURL = e.root.appending(path: "storage/\(m.identity.datasetID)/rev_\(m.identity.revision)/values.bin")
        try Data([0x00, 0x01]).write(to: valuesURL)

        let plan = try ThreeOmegaReadOnlyAnalysis.plan(
            selection: .init(sampleUIDs: [e.s.uidA]),
            rootURL: e.root,
            service: LibraryAssetService()
        )
        let entry = try #require(plan.settled.first { $0.datasetID == m.identity.datasetID })
        #expect(entry.status == "failed")
    }
}
