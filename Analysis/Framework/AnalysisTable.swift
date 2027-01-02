internal import Foundation

/// A column an analysis asks for. In a table it stands as `name_unit`, for example `temperature_K`; a text or a number without a unit
/// stands as `name` alone.
public struct AnalysisColumn: Sendable {
    public enum Need: Sendable {
        /// Every row has it.
        case required
        /// It may be missing, as a column or in single rows.
        case optional
        /// A condition: rows that differ in it are never mixed, each of its values gets a result of its own. It may be missing.
        case each
    }

    public let name: String
    /// nil: the column holds text.
    public let unit: String?
    public let need: Need
    public let meaning: String

    /// `unit` is `""` for a plain number and `"*"` when any unit will do.
    public static func number(_ name: String, unit: String, _ need: Need, _ meaning: String) -> AnalysisColumn { .init(name: name, unit: unit, need: need, meaning: meaning) }
    public static func text(_ name: String, _ need: Need, _ meaning: String) -> AnalysisColumn { .init(name: name, unit: nil, need: need, meaning: meaning) }

    /// As it stands in the first line of a table.
    public var header: String {
        switch unit {
        case nil, "": name
        case "*": "\(name)_<unit>"
        case let unit?: "\(name)_\(unit)"
        }
    }
}

/// Why something was not calculated, in words that say what to do about it.
public struct AnalysisRefusal: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ why: String) { description = why }
}

/// A table with one row for each reading. What a row may hold is up to the columns, so a few values for each temperature and whole field sweeps
/// are written the same way. The order of the rows means nothing; when it matters, a column has to say it.
public struct AnalysisTable: Codable, Equatable, Sendable {
    /// Where a row comes from, for example the id of a Dataset. Every table may have it. No analysis sees it.
    public static let source = "source"
    static let mostRows = 200_000

    /// The first line, then one line for each row, the cells separated by commas.
    public let csv: String

    public init(csv: String) { self.csv = csv }

    /// The cells under exactly this heading, as text; empty when the table has none.
    public func rows(of header: String) -> [String] {
        let lines = csv.split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        guard let place = lines.first?.firstIndex(of: header) else { return [] }
        return lines.dropFirst().map { $0[place] }
    }

    /// How a table is written, for whoever has to write one.
    public static let specification = """
    The table is a text file. The first line names the columns, every further line is one reading. Cells are separated by commas (semicolons or
    tabs work too). A column is called name_unit, for example temperature_K, and has to have exactly the unit that is asked for. Numbers are
    written like 0.0021 or 2.1e-3. A cell without a value stays empty. Lines that begin with # are skipped. Columns an analysis does not know
    are not used, and the report names them. Anybody may add a text column `source` that says where a row comes from. The order of the rows
    means nothing.
    """
}

/// What the calculation of an analysis gets: rows that share all conditions, with the columns the analysis asked for and no others. Every required
/// number is there and finite. Repeats are rows of their own.
public struct AnalysisRows: Sendable {
    let columns: [AnalysisColumn]
    /// The header as it was given, for a column of any unit.
    let headers: [String: String]
    let cells: [String: [String]]
    public let count: Int
    public var indices: Range<Int> { 0..<count }

    /// A number for each row, of a required column.
    public func numbers(_ name: String) throws -> [Double] {
        try optionalNumbers(name, .required).map { $0 ?? .nan }
    }

    /// A number for each row, nil where there is none.
    public func optionalNumbers(_ name: String) throws -> [Double?] { try optionalNumbers(name, nil) }

    /// The text of each row, nil where there is none.
    public func texts(_ name: String) throws -> [String?] {
        _ = try column(name) { $0.unit == nil }
        return (cells[name] ?? Array(repeating: "", count: count)).map { $0.isEmpty ? nil : $0 }
    }

    /// The value of a condition, which is the same for all rows; nil when nobody gave it.
    public func condition(_ name: String) throws -> Double? { try optionalNumbers(name, .each).first ?? nil }
    public func textCondition(_ name: String) throws -> String? { try texts(name).first ?? nil }

    /// The unit a column of any unit was given in.
    public func unit(_ name: String) -> String { (headers[name] ?? name).dropFirst(name.count + 1).description }

    private func optionalNumbers(_ name: String, _ need: AnalysisColumn.Need?) throws -> [Double?] {
        _ = try column(name) { $0.unit != nil && (need == nil || $0.need == need) }
        return (cells[name] ?? Array(repeating: "", count: count)).map { Double($0) }
    }

    private func column(_ name: String, _ fits: (AnalysisColumn) -> Bool) throws -> AnalysisColumn {
        guard let column = columns.first(where: { $0.name == name && fits($0) }) else {
            throw AnalysisRefusal("The calculation reads the column \(name) in a way `columns` does not say. Put it there with its unit, and as .required, .optional or .each as it is used")
        }
        return column
    }
}

extension AnalysisTable {
    /// The rows of each series: those that share every condition. Refuses whatever does not fit, and says how to put it right.
    func series(for columns: [AnalysisColumn], asked help: String) throws -> (series: [(rows: AnalysisRows, table: AnalysisTable)], unused: [String]) {
        func refuse(_ why: String) -> AnalysisRefusal { AnalysisRefusal("\(why)\n\n\(help)") }
        let lines = csv.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces.union(["\u{FEFF}"])) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard let first = lines.first, lines.count > 1 else { throw refuse("The table has no rows") }
        guard lines.count <= Self.mostRows else { throw refuse("The table has more than \(Self.mostRows) rows") }
        let separator = [",", ";", "\t"].first { first.contains($0) } ?? ","
        func split(_ line: String) -> [String] { line.components(separatedBy: separator).map { $0.trimmingCharacters(in: .whitespaces) } }

        // Which column of the analysis each column of the table is.
        let given = split(first)
        guard Set(given).count == given.count else { throw refuse("The first line names a column twice: \(first)") }
        // The report holds its table with commas between the cells, so none may hold one, also where the table came with semicolons.
        func plain(_ cell: String, _ place: String) throws -> String {
            guard !cell.contains(",") else { throw refuse("\(place): \"\(cell)\" has a comma in it. Write it without one") }
            return cell
        }
        for header in given { _ = try plain(header, "The first line") }
        var place: [String: Int] = [:], unused: [String] = []
        for (index, header) in given.enumerated() {
            // `value_error_mohm` is never the value in the unit "error_mohm".
            let column = columns.filter { header == $0.name || (header.hasPrefix("\($0.name)_") && !header.hasPrefix("\($0.name)_error")) }.max { $0.name.count < $1.name.count }
            // `voltage_error_V` beside `voltage_V` is another quantity, not the voltage in another unit.
            guard let column, header == column.header || !given.contains(column.header) else {
                if header != Self.source { unused.append(header) }
                continue
            }
            guard header == column.header || (column.unit == "*" && header != column.name) else {
                throw refuse("The column \(header) has to be given as \(column.header)\(column.unit.map { $0.isEmpty || $0 == "*" ? "" : ": convert its values to \($0)" } ?? ""). \(column.meaning)")
            }
            guard place.updateValue(index, forKey: column.name) == nil else { throw refuse("The table has \(column.name) twice") }
        }
        if let missing = columns.first(where: { $0.need == .required && place[$0.name] == nil }) {
            throw refuse("The column \(missing.header) is missing. \(missing.meaning)")
        }

        let used = columns.filter { place[$0.name] != nil }, sourceIndex = given.firstIndex(of: Self.source)
        var rows: [[String]] = []
        for (number, line) in lines.dropFirst().enumerated() {
            let cells = split(line)
            guard cells.count == given.count else { throw refuse("Row \(number + 1) has \(cells.count) cells, the first line has \(given.count): \(line)") }
            rows.append(try used.map { column in
                let cell = cells[place[column.name] ?? 0]
                guard !cell.isEmpty else {
                    if column.need == .required { throw refuse("Row \(number + 1) has no \(column.header). Every row needs one: fill it in or leave the row out") }
                    return ""
                }
                guard column.unit != nil else { return try plain(cell, "Row \(number + 1)") }
                guard let value = Double(cell), value.isFinite else { throw refuse("Row \(number + 1): \"\(cell)\" in the column \(column.header) is not a number") }
                return "\(value)"
            } + (sourceIndex.map { [try plain(cells[$0], "Row \(number + 1)")] } ?? []))
        }

        // One order for the same rows, whatever order they came in; then the rows of each series together.
        let header = used.map { given[place[$0.name] ?? 0] } + (sourceIndex == nil ? [] : [Self.source])
        let conditions = used.indices.filter { used[$0].need == .each }
        func before(_ a: [String], _ b: [String]) -> Bool {
            for index in conditions + a.indices where a[index] != b[index] {
                if let x = Double(a[index]), let y = Double(b[index]), x != y { return x < y }
                return a[index] < b[index]
            }
            return false
        }
        rows.sort(by: before)
        var series: [[[String]]] = []
        for row in rows {
            if let last = series.last?.last, conditions.allSatisfy({ last[$0] == row[$0] }) { series[series.count - 1].append(row) } else { series.append([row]) }
        }
        let headers = Dictionary(uniqueKeysWithValues: used.map { ($0.name, given[place[$0.name] ?? 0]) })
        return (series.map { rows in
            let cells = Dictionary(uniqueKeysWithValues: used.enumerated().map { index, column in (column.name, rows.map { $0[index] }) })
            return (AnalysisRows(columns: columns, headers: headers, cells: cells, count: rows.count),
                    AnalysisTable(csv: ([header] + rows).map { $0.joined(separator: ",") }.joined(separator: "\n") + "\n"))
        }, unused)
    }
}
