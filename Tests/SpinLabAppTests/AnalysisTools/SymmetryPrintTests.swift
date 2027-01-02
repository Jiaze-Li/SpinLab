import Testing
@testable import SpinLabApp
@Suite("SymmetryPrint") struct SymmetryPrintTests {
    @Test func show() throws {
        for error in [nil, 10.0] {
            let report = try SymmetryTool.run(.parse("0:100, 60:60, 120:90, 180:70, 240:110, 300:45", commonError: error))
            Issue.record("SHOW \(report.id) | \(report.summary.joined(separator: " | "))")
        }
    }
}
