import Foundation
import Testing
@testable import SpinLabDomain
@testable import SpinLabApp

/// Task 11 P5a §4.1 — the delimited text reader and its adapter, on synthetic bytes only.
struct P5aDelimitedTextTests {
    static func csv(_ lines: [String], bom: Bool = true, crlf: Bool = true) -> Data {
        var data = bom ? Data([0xEF, 0xBB, 0xBF]) : Data()
        data.append(Data((lines.joined(separator: crlf ? "\r\n" : "\n") + (crlf ? "\r\n" : "\n")).utf8))
        return data
    }

    private func load(_ data: Data) throws -> LoadedMeasurement {
        try DelimitedTextLoader().load(data: data, sourceFilePath: "x.csv")
    }

    @Test func readsBOMCRLFAndKeepsColumnOrderNamesAndValues() throws {
        let m = try load(Self.csv(["field_oe,temp,status", "-100,5.5,ok", "100.25,5.5,ok"]))
        #expect(m.format == .delimitedText && m.rowCount == 2)
        #expect(m.signals.map(\.rawLabel) == ["field_oe", "temp"])
        #expect(m.signals[0].values == [-100, 100.25])
        #expect(m.signals[1].sourceColumnIndex == 1)
        #expect(m.cellTexts["col1"] == ["5.5", "5.5"])
        #expect(m.rawMetadata?.declaredColumnNames == ["field_oe", "temp", "status"])
        // The text column stays in the Source and is named.
        #expect(m.diagnostics.contains { $0.code == DelimitedTextLoader.textColumnDiagnostic && $0.columnKey == "col2" })
    }

    @Test func lineFeedOnlyAndQuotedFieldsAreRead() throws {
        let m = try load(Self.csv(["\"a,b\",c", "\"1\",2"], bom: false, crlf: false))
        #expect(m.signals.map(\.rawLabel) == ["a,b", "c"])
        #expect(m.signals[0].values == [1])
    }

    @Test func emptyAndNanCellsAreNaNWithPerCellDiagnostics() throws {
        let m = try load(Self.csv(["a,b", "1,", "nan,3", "None,4", "2,5"]))
        #expect(m.signals[0].values[0] == 1 && m.signals[0].values[1].isNaN && m.signals[0].values[2].isNaN && m.signals[0].values[3] == 2)
        #expect(m.signals[1].values[0].isNaN)
        let cells = m.diagnostics.filter { $0.code == DelimitedTextLoader.nonNumericCellDiagnostic }
        #expect(cells.map(\.rowIndex).sorted { ($0 ?? 0) < ($1 ?? 0) } == [0, 1, 2])
        #expect(cells.count == 3)
    }

    @Test func booleanColumnsBecomeOneAndZeroWithBooleanUnit() throws {
        let m = try load(Self.csv(["ok,v", "True,1", "False,2"]))
        #expect(m.signals[0].values == [1, 0])
        #expect(m.signals[0].sourceUnit == .raw("boolean"))
    }

    @Test func refusesEmptyDuplicateAndUnterminatedFilesWhileKeepingRaggedAndMixedRows() throws {
        #expect(throws: DelimitedTextLoader.LoadError.empty) { try load(Data()) }
        #expect(throws: DelimitedTextLoader.LoadError.empty) { try load(Data([0xEF, 0xBB, 0xBF])) }
        #expect(throws: DelimitedTextLoader.LoadError.duplicateColumnName("a")) { try load(Self.csv(["a,a", "1,2"])) }
        #expect(throws: DelimitedTextLoader.LoadError.notUTF8) { try load(Data([0xFF, 0xFE, 0x00])) }
        #expect(throws: DelimitedTextLoader.LoadError.unterminatedQuote) { try load(Self.csv(["a", "\"1"])) }
        let ragged = try load(Self.csv(["a,b", "1,2", "3"]))
        #expect(ragged.rowCount == 2 && ragged.signals[1].values[1].isNaN)
        let mixed = try load(Self.csv(["a", "1", "x", "2"]))
        #expect(mixed.rowCount == 3 && mixed.signals[0].values[1].isNaN)
    }

    @Test func adapterRefusesTheUnmappedRouteAndRegistryKnowsCSV() throws {
        let adapter = StandardizationAdapterRegistry.adapter(fileName: "a.CSV", confirmedWorkflowID: nil)
        #expect(adapter?.adapterID == "delimited_text@1")
        #expect(throws: StandardizationRejected.self) {
            try adapter?.standardize(sourceBytes: Self.csv(["a", "1"]), originalFileName: "a.csv")
        }
        do {
            _ = try DelimitedTextStandardizationAdapter().load(sourceBytes: Data(), originalFileName: "a.csv")
            Issue.record("a 0-byte file must be refused")
        } catch let rejected as StandardizationRejected {
            #expect(rejected.code == "unsupported_layout")
        }
    }
}
