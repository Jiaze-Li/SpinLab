import Foundation
@testable import SpinLabApp

/// Builds a minimal, from-scratch .xlsx fixture for Phase 5A tests — no
/// helper/fixture .xlsx existed anywhere in the repo prior to this phase, so
/// this constructs one directly from raw OOXML parts (reusing
/// `XLSXWorkbookKit`'s tested cell-writing primitives for the worksheet
/// bodies) rather than adapting a hand-picked binary file. Every test that
/// needs to write to a workbook operates on a fresh temp copy of what this
/// produces — never on any real file.
enum RegistryGrowthXLSXFixture {
    static let materialSheetHeaders = ["编号", "日期", "substrate", "靶", "生长温度", "靶机距", "氧压", "能量", "预打/生长次数", "生长", "remark"]
    /// PLD-N样品's schema deliberately differs in column order, and column
    /// J here is "其他备注" (not 生长) — this is the fixture spec §6 asks
    /// for: proof that field mapping is header-driven, not positional.
    static let pldnHeaders = ["编号", "靶", "日期", "substrate", "生长温度", "靶机距", "氧压", "能量", "预打/生长次数", "其他备注", "生长"]

    struct FixtureCell {
        var header: String
        var value: String
        /// When set, this cell is written as a numeric-typed cell (an
        /// Excel date serial) instead of the usual inlineStr text every
        /// other fixture cell uses — needed to reproduce a genuine Excel
        /// date whose *display* format can omit the year (e.g. "8月2日")
        /// even though the serial always carries the full date.
        var numericSerial: Double?

        /// When true, this cell is written as a genuine shared-string cell
        /// (`t="s"`, `<v>` holding an index into `xl/sharedStrings.xml`) —
        /// the actual on-disk representation confirmed (via raw OOXML
        /// inspection of the real production registry) for a Registry 日期
        /// cell typed as literal text like "8月2日" with a `m月d日`-style
        /// custom format but NO underlying date value at all: unlike the
        /// numeric-date case above, there is no serial anywhere to recover
        /// a year from. Every other fixture cell uses `t="inlineStr"`
        /// instead, which this app's own writer always produces but which
        /// real third-party-authored workbooks (the actual production
        /// file) never do for plain typed text.
        var isSharedString: Bool = false

        init(_ header: String, _ value: String) {
            self.header = header
            self.value = value
            self.numericSerial = nil
        }

        /// A numeric-typed date cell. `value` is unused for writing (kept
        /// only so `FixtureCell` stays a single type) but is meaningless
        /// here — pass the intended display text for readability only.
        static func numericDate(_ header: String, serial: Double) -> FixtureCell {
            var cell = FixtureCell(header, "")
            cell.numericSerial = serial
            return cell
        }

        /// A genuine shared-string text cell — see `isSharedString` above.
        static func sharedString(_ header: String, _ value: String) -> FixtureCell {
            var cell = FixtureCell(header, value)
            cell.isSharedString = true
            return cell
        }
    }

    /// Builds the standard fixture workbook at `url`.
    static func build(to url: URL) throws {
        var docs: [String: XMLDocument] = [:]

        docs["LNO"] = try sheetDoc(headers: materialSheetHeaders, rows: [
            [
                FixtureCell("编号", "LNO1"),
                FixtureCell("日期", "2026.1.1"),
                FixtureCell("substrate", "STO(001)"),
                FixtureCell("靶", "LNO"),
                FixtureCell("生长温度", "650"),
                FixtureCell("靶机距", "45"),
                FixtureCell("氧压", "100"),
                FixtureCell("能量", "1.2"),
                FixtureCell("预打/生长次数", "200/3000"),
                FixtureCell("生长", "done"),
                FixtureCell("remark", "baseline")
            ],
            [FixtureCell("编号", "LNO5")],
            [FixtureCell("编号", "LNO9")],
            [FixtureCell("编号", "LNO9")]
        ])

        docs["NCO"] = try sheetDoc(headers: materialSheetHeaders, rows: [
            [
                FixtureCell("编号", "NCO1"),
                FixtureCell("日期", "2026.2.2"),
                FixtureCell("substrate", "STO(001)"),
                FixtureCell("靶", "NCO"),
                FixtureCell("生长温度", "700"),
                FixtureCell("靶机距", "50"),
                FixtureCell("氧压", "90"),
                FixtureCell("能量", "1.5"),
                FixtureCell("预打/生长次数", "100/2500"),
                FixtureCell("生长", "done")
            ]
        ])

        docs["NNO"] = try sheetDoc(headers: materialSheetHeaders, rows: [
            [FixtureCell("编号", "NNO4")]
        ])

        docs["LSMO"] = try sheetDoc(headers: materialSheetHeaders, rows: [])

        docs["PLD-N样品"] = try sheetDoc(headers: pldnHeaders, rows: [
            [
                FixtureCell("编号", "PN1"),
                FixtureCell("靶", "SRO"),
                FixtureCell("日期", "2026.3.3"),
                FixtureCell("substrate", "STO(001)"),
                FixtureCell("生长温度", "800"),
                FixtureCell("靶机距", "40"),
                FixtureCell("氧压", "80"),
                FixtureCell("能量", "2.0"),
                FixtureCell("预打/生长次数", "50/1000"),
                FixtureCell("其他备注", "note"),
                FixtureCell("生长", "done")
            ]
        ])

        let sheetOrder = ["LNO", "NCO", "NNO", "LSMO", "PLD-N样品"]
        try assemble(sheetOrder: sheetOrder, docs: docs, to: url)
    }

    /// LNO1 and LNO3 are ordinary rows. Batch LNO2 has `STO(001)` and `LAO(001)` rows, plus (when `duplicate`) a
    /// second `STO(001)` row with a different remark, so the sample key of LNO2 / STO(001) is defined twice.
    static func buildForDuplicateSampleKey(duplicate: Bool, to url: URL) throws {
        func row(_ id: String, _ substrate: String, remark: String) -> [FixtureCell] {
            [FixtureCell("编号", id), FixtureCell("substrate", substrate), FixtureCell("remark", remark)]
        }
        var rows = [
            row("LNO1", "STO(001)", remark: "ok"),
            row("LNO2", "STO(001)", remark: "first"),
            row("LNO2", "LAO(001)", remark: "second"),
            row("LNO3", "STO(001)", remark: "ok")
        ]
        if duplicate { rows.append(row("LNO2", "STO(001)", remark: "repeated")) }
        var docs: [String: XMLDocument] = [:]
        docs["LNO"] = try sheetDoc(headers: materialSheetHeaders, rows: rows)
        for name in ["NCO", "NNO", "LSMO"] { docs[name] = try sheetDoc(headers: materialSheetHeaders, rows: []) }
        docs["PLD-N样品"] = try sheetDoc(headers: pldnHeaders, rows: [])
        try assemble(sheetOrder: ["LNO", "NCO", "NNO", "LSMO", "PLD-N样品"], docs: docs, to: url)
    }

    /// LNO1's 日期 is a genuine numeric Excel serial (46236 == 2026-08-02) and the workbook also carries a non-empty
    /// `xl/sharedStrings.xml` (via a shared-string cell on another sheet). `Cell.stringValue(sharedStrings)` returns
    /// nil for a numeric cell, so a reader without a fallback to `cell.value` would drop it.
    static func buildForNumericDateWithSharedStrings(to url: URL) throws {
        let sharedStrings = SharedStringsTable()
        var docs: [String: XMLDocument] = [:]
        docs["NCO"] = try sheetDoc(headers: materialSheetHeaders, rows: [], sharedStrings: sharedStrings)
        docs["NNO"] = try sheetDoc(headers: materialSheetHeaders, rows: [], sharedStrings: sharedStrings)
        docs["LSMO"] = try sheetDoc(headers: materialSheetHeaders, rows: [], sharedStrings: sharedStrings)
        docs["PLD-N样品"] = try sheetDoc(headers: pldnHeaders, rows: [
            [.sharedString("编号", "PN900")]
        ], sharedStrings: sharedStrings)

        docs["LNO"] = try sheetDoc(headers: materialSheetHeaders, rows: [
            [
                FixtureCell("编号", "LNO1"),
                .numericDate("日期", serial: 46236),
                FixtureCell("substrate", "STO(001)"),
                FixtureCell("靶", "LNO"),
                FixtureCell("生长温度", "650"),
                FixtureCell("靶机距", "45"),
                FixtureCell("氧压", "100"),
                FixtureCell("能量", "1.2"),
                FixtureCell("预打/生长次数", "200/3000"),
                FixtureCell("生长", "done")
            ]
        ], sharedStrings: sharedStrings)

        let sheetOrder = ["LNO", "NCO", "NNO", "LSMO", "PLD-N样品"]
        try assemble(sheetOrder: sheetOrder, docs: docs, sharedStrings: sharedStrings, to: url)
    }

    // MARK: - Shared strings

    /// Accumulates text for genuine `t="s"` shared-string cells across a
    /// whole fixture workbook build, so `assemble` can emit one
    /// `xl/sharedStrings.xml` part shared by every sheet — mirroring how a
    /// real workbook's shared-strings table works. Every other fixture cell
    /// keeps using `t="inlineStr"` and never touches this table.
    final class SharedStringsTable {
        private(set) var strings: [String] = []

        func index(for text: String) -> Int {
            if let existing = strings.firstIndex(of: text) {
                return existing
            }
            strings.append(text)
            return strings.count - 1
        }
    }

    // MARK: - Worksheet body

    private static let sheetSkeleton = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData/></worksheet>"

    /// Each row is built in its own one-row document and then moved into the sheet. The
    /// `XLSXWorkbookKit` cell primitives search the whole document on every call, so writing
    /// hundreds of rows straight into one document takes tens of seconds.
    private static func sheetDoc(headers: [String], rows: [[FixtureCell]], sharedStrings: SharedStringsTable? = nil) throws -> XMLDocument {
        var doc = try XMLDocument(xmlString: sheetSkeleton, options: [.nodePreserveAll])
        let sheetData = XLSXWorkbookKit.ensureSheetData(in: &doc)

        func appendRow(_ write: (inout XMLDocument) -> Void) throws {
            var scratch = try XMLDocument(xmlString: sheetSkeleton, options: [.nodePreserveAll])
            write(&scratch)
            let scratchData = XLSXWorkbookKit.ensureSheetData(in: &scratch)
            for node in scratchData.children ?? [] {
                node.detach()
                sheetData.addChild(node)
            }
        }

        try appendRow { scratch in
            for (index, header) in headers.enumerated() {
                let column = XLSXWorkbookKit.columnLetters(from: index + 1)
                XLSXWorkbookKit.setCellValue(doc: &scratch, row: 1, column: column, value: header)
            }
        }

        for (rowOffset, cells) in rows.enumerated() {
            let rowNumber = rowOffset + 2
            try appendRow { scratch in
                for cell in cells {
                    guard let columnIndex = headers.firstIndex(of: cell.header) else {
                        fatalError("Fixture header '\(cell.header)' not present in \(headers)")
                    }
                    let column = XLSXWorkbookKit.columnLetters(from: columnIndex + 1)
                    if cell.isSharedString {
                        guard let sharedStrings else {
                            fatalError("Fixture cell for header '\(cell.header)' requested a shared-string cell but no SharedStringsTable was provided")
                        }
                        setSharedStringCellValue(doc: &scratch, row: rowNumber, column: column, index: sharedStrings.index(for: cell.value))
                        continue
                    }
                    if let serial = cell.numericSerial {
                        setNumericCellValue(doc: &scratch, row: rowNumber, column: column, serial: serial)
                    } else {
                        XLSXWorkbookKit.setCellValue(doc: &scratch, row: rowNumber, column: column, value: cell.value)
                    }
                }
            }
        }

        return doc
    }

    /// Writes a numeric-typed cell (`<v>` only, no `t` attribute — OOXML
    /// defaults an absent type to numeric), unlike every other fixture
    /// cell which goes through `XLSXWorkbookKit.setCellValue` (always
    /// `t="inlineStr"`). Mirrors `setCellValue`'s style-preserving
    /// structure via the same internal `ensure*` helpers.
    private static func setNumericCellValue(doc: inout XMLDocument, row: Int, column: String, serial: Double) {
        let sheetData = XLSXWorkbookKit.ensureSheetData(in: &doc)
        let rowElement = XLSXWorkbookKit.ensureRow(in: sheetData, row: row)
        let ref = "\(column)\(row)"
        let cellElement = XLSXWorkbookKit.ensureCell(in: rowElement, ref: ref)

        for attribute in (cellElement.attributes ?? []) where attribute.name != "r" && attribute.name != "s" {
            attribute.detach()
        }
        for child in cellElement.children ?? [] {
            child.detach()
        }
        let serialText = serial.rounded() == serial ? String(Int(serial)) : String(serial)
        let vNode = XMLElement(name: "v", stringValue: serialText)
        cellElement.addChild(vNode)
    }

    /// Writes a genuine `t="s"` shared-string cell (`<v>` holds the index
    /// into `xl/sharedStrings.xml`, written separately by `assemble`) — the
    /// real production representation for a Registry text cell like
    /// "8月2日". See `SharedStringsTable`/`FixtureCell.sharedString`.
    private static func setSharedStringCellValue(doc: inout XMLDocument, row: Int, column: String, index: Int) {
        let sheetData = XLSXWorkbookKit.ensureSheetData(in: &doc)
        let rowElement = XLSXWorkbookKit.ensureRow(in: sheetData, row: row)
        let ref = "\(column)\(row)"
        let cellElement = XLSXWorkbookKit.ensureCell(in: rowElement, ref: ref)

        for attribute in (cellElement.attributes ?? []) where attribute.name != "r" && attribute.name != "s" {
            attribute.detach()
        }
        for child in cellElement.children ?? [] {
            child.detach()
        }
        cellElement.addAttribute(XMLNode.attribute(withName: "t", stringValue: "s") as! XMLNode)
        let vNode = XMLElement(name: "v", stringValue: String(index))
        cellElement.addChild(vNode)
    }

    // MARK: - Workbook assembly

    private static func assemble(sheetOrder: [String], docs: [String: XMLDocument], sharedStrings: SharedStringsTable? = nil, to url: URL) throws {
        let fileManager = FileManager.default
        let workDir = fileManager.temporaryDirectory.appending(path: "fixture_\(UUID().uuidString)", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: workDir.appending(path: "_rels"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: workDir.appending(path: "xl/_rels"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: workDir.appending(path: "xl/worksheets"), withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workDir) }

        var sheetsXML = ""
        var relsXML = ""
        var overridesXML = ""
        for (index, name) in sheetOrder.enumerated() {
            let rId = "rId\(index + 1)"
            let file = "sheet\(index + 1).xml"
            sheetsXML += "<sheet name=\"\(xmlEscape(name))\" sheetId=\"\(index + 1)\" r:id=\"\(rId)\"/>"
            relsXML += "<Relationship Id=\"\(rId)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/\(file)\"/>"
            overridesXML += "<Override PartName=\"/xl/worksheets/\(file)\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
            guard let doc = docs[name] else { fatalError("Missing sheet doc for \(name)") }
            try doc.xmlData(options: [.nodePrettyPrint]).write(to: workDir.appending(path: "xl/worksheets/\(file)"), options: .atomic)
        }
        let stylesRelId = "rId\(sheetOrder.count + 1)"
        relsXML += "<Relationship Id=\"\(stylesRelId)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"

        var sharedStringsOverrideXML = ""
        if let sharedStrings, !sharedStrings.strings.isEmpty {
            let sharedStringsRelId = "rId\(sheetOrder.count + 2)"
            relsXML += "<Relationship Id=\"\(sharedStringsRelId)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings\" Target=\"sharedStrings.xml\"/>"
            sharedStringsOverrideXML = "<Override PartName=\"/xl/sharedStrings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml\"/>"
            let siXML = sharedStrings.strings.map { "<si><t>\(xmlEscape($0))</t></si>" }.joined()
            let sharedStringsXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" count=\"\(sharedStrings.strings.count)\" uniqueCount=\"\(sharedStrings.strings.count)\">\(siXML)</sst>"
            try write(sharedStringsXML, to: workDir.appending(path: "xl/sharedStrings.xml"))
        }

        let workbookXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets>\(sheetsXML)</sheets></workbook>"
        try write(workbookXML, to: workDir.appending(path: "xl/workbook.xml"))

        let workbookRelsXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(relsXML)</Relationships>"
        try write(workbookRelsXML, to: workDir.appending(path: "xl/_rels/workbook.xml.rels"))

        try write(stylesXML, to: workDir.appending(path: "xl/styles.xml"))

        let contentTypesXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>\(overridesXML)\(sharedStringsOverrideXML)</Types>"
        try write(contentTypesXML, to: workDir.appending(path: "[Content_Types].xml"))

        let rootRelsXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
        try write(rootRelsXML, to: workDir.appending(path: "_rels/.rels"))

        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        let output = try XLSXWorkbookKit.runProcess(executable: "/usr/bin/zip", arguments: ["-q", "-r", url.path, "."], currentDirectory: workDir)
        guard output.status == 0, fileManager.fileExists(atPath: url.path) else {
            fatalError("Fixture zip failed: \(output.stderr)")
        }
    }

    private static let stylesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
    <numFmts count="0"/>
    <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
    <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>
    <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
    <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
    <cellXfs count="8">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    </cellXfs>
    <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
    </styleSheet>
    """

    private static func write(_ string: String, to url: URL) throws {
        try string.data(using: .utf8)!.write(to: url, options: .atomic)
    }

    private static func xmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
