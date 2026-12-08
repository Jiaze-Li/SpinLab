import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("Task 11 P1 Parser Fidelity and Diagnostics")
struct Task11P1ParserFidelityTests {

    private func writeTempFile(name: String, content: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "SpinLabP1Tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: name, directoryHint: .notDirectory)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func makeRow(_ count: Int, start: Double = 1.0) -> String {
        (0..<count).map { String(format: "%.6f", start + Double($0) * 0.1) }.joined(separator: "\t")
    }

    // MARK: - P1-AC1: LVM header/layout fidelity & negative fixtures

    @Test("P1-AC1: LVM preserves concatenated/repeated headers across Field/Position/Current/Temp without guessing units")
    func lvmHeaderFidelityAllFirstColumns() throws {
        let cases: [(header: String, expectedFirst: String, hasTableau: Bool)] = [
            (
                "Field 1st X1st Y1st R1st Theta2nd X2nd Y2nd R2nd Theta1st R_HFrequency_after is zurichField 1st X1st Y1st R1st Theta2nd X2nd Y2nd R2nd Theta1st R_H",
                "Field",
                true
            ),
            (
                "Position 1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H Frequency_after is zurich Position 1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H",
                "Position",
                true
            ),
            (
                "Current1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H Frequency_after is zurich Current1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H",
                "Current",
                true
            ),
            (
                "Temp 1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H Frequency_after is zurich Temp1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H",
                "Temp",
                false
            )
        ]

        for (index, item) in cases.enumerated() {
            let markerBlock = item.hasTableau ? "\nTableau:\n" : "\n"
            let content = "\(item.header)\n\(markerBlock)\(makeRow(11, start: 0.5))\n\(makeRow(11, start: 1.5))\n"
            let url = try writeTempFile(name: "hdr_\(index).lvm", content: content)
            defer { cleanup(url) }

            let loaded = try ZurichLVMLoader().load(fileURL: url)
            #expect(loaded.rowCount == 2)
            #expect(loaded.signals.count == 11)
            #expect(loaded.rawMetadata?.rawHeaderText == item.header)
            #expect(loaded.rawMetadata?.firstColumnHeaderName == item.expectedFirst)
            #expect(loaded.rawMetadata?.declaredColumnNames.count == 21)
            #expect(loaded.rawMetadata?.declaredColumnNames.first == item.expectedFirst)
            #expect(loaded.rawMetadata?.declaredColumnNames[10] == "Frequency_after")
            #expect(loaded.rawMetadata?.declaredColumnNames[11] == item.expectedFirst)
            #expect(loaded.rawMetadata?.declaredColumnNames[20] == "1st R_H")
            #expect(loaded.rawMetadata?.hasTableauMarker == item.hasTableau)
            #expect(loaded.rawMetadata?.detectedDataColumnCount == 11)
            for (colIdx, col) in loaded.signals.enumerated() {
                #expect(col.stableSourceKey == "col\(colIdx)")
                #expect(col.rawLabel == nil)
                #expect(col.sourceUnit == .undeclared)
                #expect(col.physicalQuantityID == nil)
            }
        }
    }

    @Test("P1-AC1: trailing empty tab does not create a 12th column; non-numeric and short rows are diagnosed")
    func lvmTrailingEmptyTabAndNegativeFixtures() throws {
        let row1 = makeRow(11, start: 1.0) + "\t"
        let row2 = "0.1\tbad\t0.3\t0.4\t0.5\t0.6\t0.7\t0.8\t0.9\t1.0\t1.1\t"
        let shortRow = "0.1\t0.2\t0.3"
        let content = "Field 1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H Frequency_after\n\nTableau:\n\(row1)\n\(row2)\n\(shortRow)\n"
        let url = try writeTempFile(name: "trailing_tab.lvm", content: content)
        defer { cleanup(url) }

        let loaded = try ZurichLVMLoader().load(fileURL: url)
        #expect(loaded.signals.count == 11)
        #expect(loaded.rowCount == 2)
        #expect(loaded.signals[1].values[1].isNaN)
        #expect(loaded.diagnostics.contains { $0.code == "field.nonNumeric" && $0.columnKey == "col1" && $0.rowIndex == 1 })
        #expect(loaded.diagnostics.contains { $0.code == "malformedRow.dropped" && $0.rowIndex == 2 })
        #expect(!loaded.diagnostics.contains { $0.code == "layout.unsupportedLayout" })
    }

    @Test("P1-AC1: 21-column LVM preserves all 21 columns, two-segment 21 header names, and emits layout.unsupportedLayout")
    func lvm21ColumnsPreservedAndDiagnosed() throws {
        let header = "Field 1st X1st Y1st R1st Theta2nd X2nd Y2nd R2nd Theta1st R_HFrequency_after is zurichField 1st X1st Y1st R1st Theta2nd X2nd Y2nd R2nd Theta1st R_H"
        let content = "\(header)\n\nTableau:\n\(makeRow(21, start: 0.1))\n\(makeRow(21, start: 0.2))\n"
        let url = try writeTempFile(name: "twenty_one.lvm", content: content)
        defer { cleanup(url) }

        let loaded = try ZurichLVMLoader().load(fileURL: url)
        #expect(loaded.signals.count == 21)
        #expect(loaded.rowCount == 2)
        #expect(abs(loaded.signals[20].values[0] - 2.1) < 1e-9)
        #expect(loaded.rawMetadata?.firstColumnHeaderName == "Field")
        #expect(loaded.rawMetadata?.declaredColumnNames.count == 21)
        #expect(loaded.rawMetadata?.detectedDataColumnCount == 21)
        #expect(loaded.diagnostics.contains { $0.code == "layout.unsupportedLayout" })
        for (i, col) in loaded.signals.enumerated() {
            #expect(col.stableSourceKey == "col\(i)")
            #expect(col.sourceUnit == .undeclared)
            #expect(col.physicalQuantityID == nil)
        }
    }

    @Test("P1-AC2: mixed-width LVM (11/11/12, 11/11/14, 11/11/21) is blocked from silent truncation in V2 and V1")
    func mixedWidth11And21Blocked() throws {
        let header = "Field 1st X1st Y1st R1st Theta2nd X2nd Y2nd R2nd Theta1st R_HFrequency_after is zurichField 1st X1st Y1st R1st Theta2nd X2nd Y2nd R2nd Theta1st R_H"
        for extraWidth in [12, 14, 21] {
            let content = "\(header)\n\nTableau:\n\(makeRow(11, start: 0.1))\n\(makeRow(11, start: 0.2))\n\(makeRow(extraWidth, start: 0.3))\n"
            let url = try writeTempFile(name: "mixed_11_\(extraWidth)_293K.lvm", content: content)
            defer { cleanup(url) }

            let loaded = try ZurichLVMLoader().load(fileURL: url)
            #expect(loaded.diagnostics.contains { $0.code == "layout.unsupportedLayout" })

            let bytes = try Data(contentsOf: url)
            do {
                _ = try ZurichLVMStandardizationAdapter().standardize(sourceBytes: bytes, originalFileName: "mixed_\(extraWidth).lvm")
                Issue.record("Expected ZurichLVMStandardizationAdapter to reject mixed 11/\(extraWidth)-column LVM")
            } catch let rejected as StandardizationRejected {
                #expect(rejected.code == "unsupported_layout")
            }

            #expect(throws: ThreeOmegaLVMParser.ParseError.self) {
                _ = try ThreeOmegaLVMParser().parse(fileURL: url, temperatureOverride: 293, kindOverride: .fieldSweep)
            }
            #expect(throws: IVLVMParser.ParseError.self) {
                _ = try IVLVMParser().parse(fileURL: url, temperatureOverride: 293, fieldOverride: 0)
            }
            #expect(throws: XYRotationLVMParser.ParseError.self) {
                _ = try XYRotationLVMParser().parse(fileURL: url, temperatureOverride: 293)
            }
        }
    }

    @Test("P1-AC1: MeasurementTableCodec round-trips rawMetadata and decodes legacy tables without rawMetadata")
    func codecRoundTripsRawMetadataAndKeepsBackwardCompatibility() throws {
        let meta = MeasurementRawMetadata(
            rawHeaderText: "Field 1st X...",
            firstColumnHeaderName: "Field",
            declaredColumnNames: ["Field", "1st X"],
            detectedDataColumnCount: 11,
            hasTableauMarker: true
        )
        let m = LoadedMeasurement(
            sourceFilePath: "/tmp/a.lvm",
            format: .zurichLVM,
            signals: [
                MeasurementColumn(stableSourceKey: "col0", rawLabel: nil, sourceColumnIndex: 0, values: [1.0], sourceUnit: .undeclared, physicalQuantityID: nil)
            ],
            rowCount: 1,
            diagnostics: [],
            rawMetadata: meta
        )
        let encoded = try MeasurementTableCodec.encode(m)
        let files = Dictionary(uniqueKeysWithValues: encoded.files.map { ($0.name, $0.data) })
        let decoded = try MeasurementTableCodec().decode(files: files)
        #expect(decoded.rawMetadata == meta)

        // Strip rawMetadata key to simulate a pre-P1 measurement_table_v1 Dataset.
        let legacyJSON = try JSONSerialization.jsonObject(with: files[MeasurementTableCodec.columnsFile]!) as! [String: Any]
        var stripped = legacyJSON
        stripped.removeValue(forKey: "rawMetadata")
        let legacyData = try JSONSerialization.data(withJSONObject: stripped)
        var legacyFiles = files
        legacyFiles[MeasurementTableCodec.columnsFile] = legacyData
        let legacyDecoded = try MeasurementTableCodec().decode(files: legacyFiles)
        #expect(legacyDecoded.rawMetadata == nil)
        #expect(legacyDecoded.rowCount == 1)
    }

    // MARK: - P1-AC2: 21-col safety block across V1 & V2

    @Test("P1-AC2: 21-col LVM is rejected by V2 standardization and all V1 LVM parsers/use cases with visible reason")
    func twentyOneColumnBlockedAcrossAllConsumers() throws {
        let header = "Field 1st X1st Y1st R1st Theta2nd X2nd Y2nd R2nd Theta1st R_HFrequency_after is zurichField 1st X1st Y1st R1st Theta2nd X2nd Y2nd R2nd Theta1st R_H"
        let content = "\(header)\n\nTableau:\n\(makeRow(21, start: 0.1))\n\(makeRow(21, start: 0.2))\n"
        let url = try writeTempFile(name: "S001_3w_293K_1mA.lvm", content: content)
        defer { cleanup(url) }

        // V2 Standardization Adapter
        let bytes = try Data(contentsOf: url)
        do {
            _ = try ZurichLVMStandardizationAdapter().standardize(sourceBytes: bytes, originalFileName: "S001_3w_293K_1mA.lvm")
            Issue.record("Expected ZurichLVMStandardizationAdapter to reject 21-column LVM")
        } catch let rejected as StandardizationRejected {
            #expect(rejected.code == "unsupported_layout")
            #expect(rejected.detail.contains("21"))
        }

        // V1 Parsers
        #expect(throws: ThreeOmegaLVMParser.ParseError.self) {
            _ = try ThreeOmegaLVMParser().parse(fileURL: url, temperatureOverride: 293, kindOverride: .fieldSweep)
        }
        #expect(throws: IVLVMParser.ParseError.self) {
            _ = try IVLVMParser().parse(fileURL: url, temperatureOverride: 293, fieldOverride: 0)
        }
        #expect(throws: XYRotationLVMParser.ParseError.self) {
            _ = try XYRotationLVMParser().parse(fileURL: url, temperatureOverride: 293)
        }

        // V1 UseCases surface rejection in warnings and produce no sweeps
        let hit = WorkflowMeasurementSearchHit(
            sidecarPath: "/tmp/fake.json",
            measurementFilePath: url.path,
            sourceFilePath: url.path,
            workflowID: "3w",
            workflowDisplayName: "3w",
            workflowCanonicalID: "3w",
            batchID: "B1",
            sampleKey: "S001",
            sampleSubstrate: "Si",
            conditions: ["temperature": "293K"],
            channels: [],
            appliedAt: Date(timeIntervalSince1970: 0)
        )
        let r3w = IngestThreeOmegaSelectionsUseCase().execute(hits: [hit])
        #expect(r3w.fieldSweeps.isEmpty)
        #expect(r3w.warnings.contains { $0.contains("21") && $0.localizedCaseInsensitiveContains("not yet supported") })

        let rIV = IngestIVSelectionsUseCase().execute(hits: [hit])
        #expect(rIV.sweeps.isEmpty)
        #expect(rIV.warnings.contains { $0.contains("21") && $0.localizedCaseInsensitiveContains("not yet supported") })

        let rXY = IngestXYRotationSelectionsUseCase().execute(hits: [hit])
        #expect(rXY.sweeps.isEmpty)
        #expect(rXY.warnings.contains { $0.contains("21") && $0.localizedCaseInsensitiveContains("not yet supported") })

        let rRT = AnalyzeRTWorkflowUseCase().execute(hit: hit, workflowID: "rt")
        #expect(rRT.temperatureK.isEmpty)
        #expect(rRT.warnings.contains { $0.contains("21") && $0.localizedCaseInsensitiveContains("not yet supported") })
    }

    @Test("P1-AC2: LVM loader diagnostics reach 3w, IV, XY, and RT use-case warnings on 10/11-col files")
    func lvmDiagnosticsReachUseCases() throws {
        let badRow = "0.1\tbad\t0.3\t0.4\t0.5\t0.6\t0.7\t0.8\t0.9\t100.0\t317.0"
        let goodRow = "0.2\t0.2\t0.3\t0.4\t0.5\t0.6\t0.7\t0.8\t0.9\t100.0\t317.0"
        let content = "Field 1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H Frequency_after\n\nTableau:\n\(badRow)\n\(goodRow)\n"
        let url = try writeTempFile(name: "S001_293K.lvm", content: content)
        defer { cleanup(url) }

        let hit = WorkflowMeasurementSearchHit(
            sidecarPath: "/tmp/fake.json",
            measurementFilePath: url.path,
            sourceFilePath: url.path,
            workflowID: "3w",
            workflowDisplayName: "3w",
            workflowCanonicalID: "3w",
            batchID: "B1",
            sampleKey: "S001",
            sampleSubstrate: "Si",
            conditions: ["temperature": "293K"],
            channels: [],
            appliedAt: Date(timeIntervalSince1970: 0)
        )
        #expect(IngestThreeOmegaSelectionsUseCase().execute(hits: [hit]).warnings.contains { $0.contains("not a number") })
        #expect(IngestIVSelectionsUseCase().execute(hits: [hit]).warnings.contains { $0.contains("not a number") })
        #expect(IngestXYRotationSelectionsUseCase().execute(hits: [hit]).warnings.contains { $0.contains("not a number") })
        #expect(AnalyzeRTWorkflowUseCase().execute(hit: hit, workflowID: "rt").warnings.contains { $0.contains("not a number") })
    }

    // MARK: - P1-AC3: DAT 41-col & legitimate trailing omission

    @Test("P1-AC3: DAT 41-col with 23-field trailing omission suppresses per-row noise while preserving real errors and NaNs")
    func dat41ColTrailingOmissionAndRealErrors() throws {
        var headerCols = ["Comment", "Time Stamp (sec)", "Temperature (K)", "Magnetic Field (Oe)", "Sample Position (deg)"]
        for i in 5..<41 {
            headerCols.append("Col\(i) (Ohm)")
        }
        let headerLine = headerCols.joined(separator: ",")

        // Row 0 & Row 1: 23 fields (legitimate trailing 18-col omission), Row 1 has blank mid-row field
        let row0 = (["", "10.0", "300.0", "1000.0", "0.0"] + (5..<23).map { Double($0).description }).joined(separator: ",")
        let row1 = (["", "11.0", "300.0", "", "0.0"] + (5..<23).map { Double($0).description }).joined(separator: ",")
        // Row 2: genuinely short malformed row (4 fields)
        let row2 = ",12.0,300.0,1000.0"
        // Row 3: extra non-empty fields beyond 41 (43 fields)
        let row3 = (["", "13.0", "300.0", "1000.0", "0.0"] + (5..<43).map { Double($0).description }).joined(separator: ",")

        let content = "[Header]\n[Data]\n\(headerLine)\n\(row0)\n\(row1)\n\(row2)\n\(row3)\n"
        let url = try writeTempFile(name: "ppms41.dat", content: content)
        defer { cleanup(url) }

        let loaded = try PPMSDATLoader().load(fileURL: url)
        #expect(loaded.signals.count == 41)
        #expect(loaded.rowCount == 4)

        // Values & NaN alignment preserved
        #expect(loaded.signals[2].values[0] == 300.0)
        #expect(loaded.signals[3].values[0] == 1000.0)
        #expect(loaded.signals[3].values[1].isNaN) // mid-row blank stays NaN, not 0
        #expect(loaded.signals[22].values[0] == 22.0)
        #expect(loaded.signals[23].values[0].isNaN) // omitted trailing col stays NaN

        // Diagnostics: 1 summary for trailing omission, NO per-row tooFewFields for rows 0/1,
        // YES tooFewFields for row 2, YES tooManyFields for row 3.
        let tooFew = loaded.diagnostics.filter { $0.code == "malformedRow.tooFewFields" }
        #expect(tooFew.count == 1)
        #expect(tooFew.first?.rowIndex == 2)
        let tooMany = loaded.diagnostics.filter { $0.code == "malformedRow.tooManyFields" }
        #expect(tooMany.count == 1)
        #expect(tooMany.first?.rowIndex == 3)
        let summaries = loaded.diagnostics.filter { $0.code == "layout.trailingEmptyFieldsOmitted" }
        #expect(summaries.count == 1)
    }

    @Test("P1-AC3: damaged DAT where every row has arbitrary short width (41->10) still reports malformedRow.tooFewFields")
    func datUniformDamagedShortRowsStillDiagnosed() throws {
        var headerCols = ["Comment", "Time Stamp (sec)", "Temperature (K)", "Magnetic Field (Oe)", "Sample Position (deg)"]
        for i in 5..<41 {
            headerCols.append("Col\(i) (Ohm)")
        }
        let headerLine = headerCols.joined(separator: ",")
        let short10 = (["", "10.0", "300.0", "1000.0", "0.0"] + (5..<10).map { Double($0).description }).joined(separator: ",")
        let content = "[Header]\n[Data]\n\(headerLine)\n\(short10)\n\(short10)\n"
        let url = try writeTempFile(name: "damaged_uniform_short.dat", content: content)
        defer { cleanup(url) }

        let loaded = try PPMSDATLoader().load(fileURL: url)
        #expect(loaded.diagnostics.filter { $0.code == "malformedRow.tooFewFields" }.count == 2)
        #expect(!loaded.diagnostics.contains { $0.code == "layout.trailingEmptyFieldsOmitted" })
    }
}
