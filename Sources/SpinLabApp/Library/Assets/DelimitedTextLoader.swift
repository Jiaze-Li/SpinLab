import Foundation
import SpinLabDomain

// MARK: - Task 11 P5a — the `delimitedText` reader (specs/07 §3, design §4.1)
//
// Reads one comma-separated file: UTF-8 (a BOM is allowed), CRLF or LF, RFC 4180 quoting; the first row
// is the header. It owns file grammar and numeric conversion only; what a column means is the Mapping
// Profile's business. Nothing is dropped silently: a file that cannot be read as a rectangular table is
// refused, a cell that is not a number becomes NaN with a per-cell diagnostic, and a column that holds
// text only stays in the Source and is named in a diagnostic.

struct DelimitedTextLoader {
    enum LoadError: Error, LocalizedError, Equatable {
        case notUTF8
        case empty
        case missingHeader
        case emptyColumnName(column: Int)
        case duplicateColumnName(String)
        case unterminatedQuote

        var errorDescription: String? {
            switch self {
            case .notUTF8: return "the file is not UTF-8 text"
            case .empty: return "the file is empty"
            case .missingHeader: return "the file has no header row"
            case let .emptyColumnName(column): return "column \(column) has no name in the header"
            case let .duplicateColumnName(name): return "the header names column '\(name)' more than once"
            case .unterminatedQuote: return "a quoted field is not closed"
            }
        }
    }

    static let textColumnDiagnostic = "delimitedText.textColumnKeptInSource"
    static let nonNumericCellDiagnostic = "delimitedText.cellNotNumeric"
    static let booleanUnit = "boolean"

    func load(data: Data, sourceFilePath: String) throws -> LoadedMeasurement {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        guard let text = String(data: bytes, encoding: .utf8) else { throw LoadError.notUTF8 }
        let records = try Self.records(in: text)
        guard let header = records.first else { throw LoadError.empty }
        let names = header.map { $0.trimmingCharacters(in: .whitespaces) }
        guard !(names.count == 1 && names[0].isEmpty) else { throw LoadError.missingHeader }
        var seen: Set<String> = []
        for (index, name) in names.enumerated() {
            guard !name.isEmpty else { throw LoadError.emptyColumnName(column: index) }
            guard seen.insert(name).inserted else { throw LoadError.duplicateColumnName(name) }
        }
        var diagnostics: [MeasurementDiagnostic] = []
        let rows: [[String]] = Array(records.dropFirst()).enumerated().map { index, rawRow in
            var row = rawRow
            if row.count < names.count {
                diagnostics.append(MeasurementDiagnostic(
                    code: "malformedRow.tooFewFields",
                    message: "Data row \(index) had \(row.count) fields, the header has \(names.count); missing fields kept empty.",
                    columnKey: nil, rowIndex: index
                ))
                row += Array(repeating: "", count: names.count - row.count)
            } else if row.count > names.count {
                diagnostics.append(MeasurementDiagnostic(
                    code: "malformedRow.tooManyFields",
                    message: "Data row \(index) had \(row.count) fields, the header has \(names.count); extra fields ignored.",
                    columnKey: nil, rowIndex: index
                ))
                row = Array(row.prefix(names.count))
            }
            return row
        }

        var signals: [MeasurementColumn] = []
        var texts: [String: [String]] = [:]
        for (index, name) in names.enumerated() {
            let cells = rows.map { $0[index].trimmingCharacters(in: .whitespaces) }
            let key = "col\(index)"
            switch Self.classify(cells) {
            case .text:
                diagnostics.append(MeasurementDiagnostic(
                    code: Self.textColumnDiagnostic,
                    message: "Column '\(name)' holds text, which a numeric table cannot store; it stays in the original file.",
                    columnKey: key
                ))
            case let .numeric(values, isBoolean):
                for (row, cell) in cells.enumerated() where !values[row].isFinite && Double(cell)?.isInfinite != true {
                    diagnostics.append(MeasurementDiagnostic(
                        code: Self.nonNumericCellDiagnostic,
                        message: "Column '\(name)', row \(row): '\(cell)' is not a number; stored as a missing value.",
                        columnKey: key, rowIndex: row
                    ))
                }
                signals.append(MeasurementColumn(
                    stableSourceKey: key, rawLabel: name, sourceColumnIndex: index, values: values,
                    sourceUnit: isBoolean ? .raw(Self.booleanUnit) : .undeclared
                ))
                texts[key] = cells
            }
        }
        return LoadedMeasurement(
            sourceFilePath: sourceFilePath, format: .delimitedText, signals: signals, rowCount: rows.count,
            diagnostics: diagnostics,
            rawMetadata: MeasurementRawMetadata(
                firstColumnHeaderName: names.first, declaredColumnNames: names, detectedDataColumnCount: names.count
            ),
            cellTexts: texts
        )
    }

    private enum Kind {
        case text
        case numeric([Double], isBoolean: Bool)
    }

    private static let missingSpellings: Set<String> = ["", "nan", "none", "null"]

    private static func classify(_ cells: [String]) -> Kind {
        let present = cells.filter { !missingSpellings.contains($0.lowercased()) }
        if !present.isEmpty, present.allSatisfy({ ["true", "false"].contains($0.lowercased()) }) {
            return .numeric(cells.map { cell in
                switch cell.lowercased() {
                case "true": 1
                case "false": 0
                default: .nan
                }
            }, isBoolean: true)
        }
        let numeric = present.filter { Double($0) != nil }
        if !present.isEmpty, numeric.isEmpty { return .text }
        return .numeric(cells.map { cell in
            guard !missingSpellings.contains(cell.lowercased()), let value = Double(cell) else { return .nan }
            return value.isNaN ? .nan : value
        }, isBoolean: false)
    }

    /// RFC 4180 records. A quoted field may hold commas, doubled quotes and line breaks; a blank line
    /// (only at the very end in practice) is not a record.
    static func records(in text: String) throws -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var inQuotes = false
        var fieldStarted = false
        var iterator = text.unicodeScalars.makeIterator()
        var pending = iterator.next()
        func endRecord() {
            if !(record.isEmpty && field.isEmpty && !fieldStarted) {
                record.append(field)
                records.append(record)
            }
            record = []
            field = ""
            fieldStarted = false
        }
        while let scalar = pending {
            pending = iterator.next()
            if inQuotes {
                if scalar == "\"" {
                    if pending == "\"" {
                        field.unicodeScalars.append("\"")
                        pending = iterator.next()
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.unicodeScalars.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"" where field.isEmpty && !fieldStarted:
                inQuotes = true
                fieldStarted = true
            case ",":
                record.append(field)
                field = ""
                fieldStarted = true
            case "\r":
                if pending == "\n" { pending = iterator.next() }
                endRecord()
            case "\n":
                endRecord()
            default:
                field.unicodeScalars.append(scalar)
                fieldStarted = true
            }
        }
        guard !inQuotes else { throw LoadError.unterminatedQuote }
        endRecord()
        return records
    }
}

/// `delimitedText` (`.csv`). It only standardizes through a Mapping Profile: with no profile there is
/// no faithful version-1 form, so the unmapped route refuses and the Source stays.
struct DelimitedTextStandardizationAdapter: MeasurementTableLoadingAdapter {
    var adapterID: String { "delimited_text@1" }

    func load(sourceBytes: Data, originalFileName: String) throws -> LoadedMeasurement {
        do {
            return try DelimitedTextLoader().load(data: sourceBytes, sourceFilePath: originalFileName)
        } catch let error as DelimitedTextLoader.LoadError {
            let code: String
            switch error {
            case .empty, .missingHeader: code = "unsupported_layout"
            default: code = "parse_error"
            }
            throw StandardizationRejected(code: code, detail: error.localizedDescription)
        }
    }

    func standardize(sourceBytes: Data, originalFileName: String) throws -> [StandardizedDatasetItem] {
        _ = try load(sourceBytes: sourceBytes, originalFileName: originalFileName)
        throw StandardizationRejected(code: "mapping_required", detail: "a delimited text file is standardized only through a Mapping Profile")
    }
}
