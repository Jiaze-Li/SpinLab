import AnalysisList
import Foundation
import Testing
@testable import AnalysisFramework

/// What holds for every analysis, whichever it is: a table that fits goes in and a report comes out, the same one every time; a table that
/// does not fit is refused with what to do about it.
struct FrameworkTests {
    /// A stand-in for any analysis: the largest value of each series.
    let largest = Analysis(
        title: "最大值", answers: "which value is the largest", example: "-",
        columns: [
            .number("temperature", unit: "K", .required, "The temperature"), .number("value", unit: "*", .required, "Anything"), .number("value_error", unit: "*", .optional, "Its error"),
            .number("harmonic", unit: "", .each, "The harmonic"), .text("device", .each, "The device"), .text("note", .optional, "Words"),
        ],
        help: "-", methods: [.init(formula: "max", paper: "-", doi: "-")], version: 1
    ) { rows in
        guard rows.count > 1 else { throw AnalysisRefusal("one value has no largest") }
        let values = try rows.numbers("value"), known = try rows.optionalNumbers("value_error").compactMap { $0 }.count
        return try .init(state: "found", score: 1, summary: ["\(significant(values.max() ?? 0)) \(rows.unit("value"))", "\(known) errors, harmonic \(rows.condition("harmonic") ?? 0), \(rows.texts("note").compactMap { $0 })"])
    }.named("largest")

    let table = """
    # made up
    source, temperature_K, value_mohm, value_error_mohm, harmonic, device, temperature_error_K
    d1, 10, 5, 0.1, 3, b, x

    d2, 20, 4, , 3, b, x
    d3, 20, 9, 0.2, 3, a, x
    d4, 10, 7, , 1, a, x
    d5, 20, 8, , 1, a, x
    """

    @Test func eachSeriesOfRowsThatShareAllConditionsGivesOneReport() throws {
        let outcome = try largest.run(.init(csv: table))
        #expect(outcome.reports.map(\.conditions) == [["harmonic 1", "device a"], ["harmonic 3", "device b"]])
        #expect(outcome.reports.map(\.summary) == [["8 mohm", "0 errors, harmonic 1.0, []"], ["5 mohm", "1 errors, harmonic 3.0, []"]])
        #expect(outcome.refused.map(\.reason) == ["one value has no largest"] && outcome.unusedColumns == ["temperature_error_K"])
        #expect(outcome.reports[1].table.csv == "temperature_K,value_mohm,value_error_mohm,harmonic,device,source\n10.0,5.0,0.1,3.0,b,d1\n20.0,4.0,,3.0,b,d2\n")
        #expect(outcome.text.hasPrefix("largest · harmonic 1 · device a\n8 mohm\n") && outcome.text.contains("没有结果：one value has no largest") && outcome.text.hasSuffix("没有用到：temperature_error_K"))
    }

    @Test func theSameRowsGiveTheSameReportInAnyOrderAndFromTheReportItself() throws {
        let outcome = try largest.run(.init(csv: table)), lines = table.split(separator: "\n")
        let turned = ([lines[1]] + lines.dropFirst(2).reversed()).joined(separator: "\r\n").replacingOccurrences(of: ",", with: ";")
        #expect(try largest.run(.init(csv: "\u{FEFF}" + turned)) == outcome)
        let kept = try JSONDecoder().decode(AnalysisReport.self, from: JSONEncoder().encode(outcome.reports[1]))
        #expect(try kept == outcome.reports[1] && largest.run(kept.table).reports == [kept])
    }

    @Test(arguments: [
        ("", "has no rows"), ("temperature_K,value_V", "has no rows"), ("temperature_K\n1", "value_<unit> is missing"), ("value_V\n1", "temperature_K is missing. The temperature"),
        ("temperature_C,value_V\n1,2", "temperature_C has to be given as temperature_K: convert its values to K"), ("temperature,value_V\n1,2", "given as temperature_K"),
        ("temperature_K,value\n1,2", "given as value_<unit>"), ("harmonic_1,temperature_K,value_V\n1,1,2", "given as harmonic."), ("temperature_K,value_V,value_V\n1,2,3", "twice"),
        ("temperature_K,value_V,value_mV\n1,2,3", "value twice"), ("temperature_K,value_V\n1", "Row 1 has 1 cells"), ("temperature_K,value_V\n1,2\n3,x", "Row 2: \"x\" in the column value_<unit> is not a number"),
        ("temperature_K,value_V\n1,nan", "not a number"), ("temperature_K,value_V\n,2", "Row 1 has no temperature_K"), ("temperature_K;value_V;device\n1;2;a,b", "comma"), ("temperature_K;value_V;source\n1;2;a,b", "comma"),
    ])
    func whatDoesNotFitIsRefusedWithWhatToDo(csv: String, why: String) {
        #expect { try largest.run(.init(csv: csv)) } throws: { error in
            let text = "\(error)"
            return text.contains(why) && text.contains("temperature_K (needed): The temperature") && text.contains(AnalysisTable.specification)
        }
    }

    @Test func aCalculationReadsOnlyWhatItAskedFor() throws {
        for read in [{ try $0.numbers("field").count }, { try $0.numbers("value_error").count }, { try $0.texts("value").count }, { try $0.optionalNumbers("device").count }] as [@Sendable (AnalysisRows) throws -> Int] {
            let analysis = Analysis(title: "-", answers: "-", example: "-", columns: largest.columns, help: "-", methods: [], version: 1) { _ = try read($0); return .init(state: "-", summary: ["-"]) }
            #expect(try analysis.run(.init(csv: table)).refused.allSatisfy { $0.reason.contains("in a way `columns` does not say") })
        }
    }

    @Test func everyAnalysisSaysWhatItAnswersAndTakes() {
        #expect(Set(analyses.map(\.name)).count == analyses.count)
        for analysis in analyses {
            #expect(!analysis.name.isEmpty && !analysis.title.isEmpty && !analysis.answers.isEmpty && !analysis.help.isEmpty && !analysis.methods.isEmpty)
            #expect(analysis.columns.allSatisfy { analysis.manual.contains($0.header) && !$0.meaning.isEmpty } && Set(analysis.columns.map(\.name)).count == analysis.columns.count)
        }
    }

    /// The report belongs to its rows alone: not to what was calculated before, nor to what else is in the table.
    @Test(arguments: analyses.map(\.name))
    func nothingStaysFromOneCalculationToTheNext(name: String) throws {
        let analysis = try #require(analyses.first { $0.name == name })
        let example = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Tools/\(name.capitalized)/example.csv")
        let reports = try analysis.run(.init(csv: String(contentsOf: example, encoding: .utf8))).reports
        #expect(!reports.isEmpty)
        for report in reports + reports.reversed() { #expect(try analysis.run(report.table).reports.first?.summary == report.summary) }
    }

    @Test func anErrorIsNeverTakenForItsValue() throws {
        let value = Analysis(title: "-", answers: "-", example: "-", columns: [.number("value", unit: "*", .required, "Anything")], help: "-", methods: [], version: 1) { .init(state: "-", summary: ["\($0.unit("value"))"]) }.named("value")
        #expect(throws: AnalysisRefusal.self) { try value.run(.init(csv: "value_error_mohm\n1\n")) }
        let outcome = try value.run(.init(csv: "value_error_mohm,value_mohm\n1,2\n"))
        #expect(outcome.reports.first?.summary == ["mohm"] && outcome.unusedColumns == ["value_error_mohm"])
        #expect(AnalysisTable(csv: "value_error_mohm,value\n1,2\n").rows(of: "value") == ["2"])
    }

    @Test func numbersInWords() {
        #expect([0.0021534, 123.4, 1234.6, 999.7, 12, -0.5].map { significant($0) } == ["0.00215", "123", "1235", "1000", "12", "-0.5"] && significant(300, 6) == "300")
        #expect(rounded(0.123456789) == 0.12346 && rounded(.nan) == 0 && rounded(-1234567) == -1234600)
    }
}
