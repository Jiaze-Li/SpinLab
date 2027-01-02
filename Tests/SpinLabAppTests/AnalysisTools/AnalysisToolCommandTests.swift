import Analyses
import AnalysisCommon
import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// `tool <name>` as an agent calls it.
@Suite("Analysis tool command")
struct AnalysisToolCommandTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "tool-results-\(UUID().uuidString)", directoryHint: .isDirectory)
    static let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../Analysis/Examples").standardizedFileURL

    func run(_ words: [String]) throws -> (output: String?, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.isolation = nil
        environment.toolResultsFolder = folder
        environment.configureRules = { Issue.record("An analysis needs no Rules Book"); return "" }
        environment.makeService = { fatalError("An analysis of a table reads no Library") }
        return try InboxAgentCommandLine.run(command: "tool", arguments: ["SpinLab", "--inbox-agent", "tool"] + words, environment: environment)
    }

    func results(_ words: [String]) throws -> [AnalysisToolResult] {
        try JSONDecoder().decode([AnalysisToolResult].self, from: Data(try #require(try run(words).output).utf8))
    }

    @Test("SpinLab gives the report somebody without SpinLab gets, under an id, and the id gives it again", arguments: Analyses.all.map(\.name))
    func resultByID(name: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try results([name, "--in", Self.examples.appending(path: "\(name).csv").path])
        let alone = try String(contentsOf: Self.examples.appending(path: "\(name).txt"), encoding: .utf8)
        #expect(first.map(\.report.text).joined(separator: "\n\n") + "\n" == alone)
        let id = try #require(first.first?.id)
        #expect(id.hasPrefix("\(name.prefix(3))-") && id.count == 12 && Set(first.map(\.id)).count == first.count)
        #expect(try results([name, "--result", id]) == [first[0]])
        // A kept answer somebody changed is not repeated but calculated again, and the exit code says so.
        let file = folder.appending(path: "\(id).json")
        try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: first[0].report.state, with: "certain").write(to: file, atomically: true, encoding: .utf8)
        let again = try run([name, "--result", id])
        #expect(again.exitCode == 1 && again.output?.contains("certain") == false)
        #expect(throws: AppError.self) { try run([name, "--result", "\(name.prefix(3))-00000000"]) }
    }

    @Test("Without a name it lists the analyses; wrong words are refused with the usage")
    func words() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for words in [[], ["list"]] { #expect(try run(words).output?.hasPrefix(Analyses.list) == true) }
        #expect(Analyses.list.contains("几重对称"))
        let file = folder.appending(path: "table.csv")
        try "angle_deg,value\n0,1\n30,2\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(try run(["symmetry", "--help"]).output?.contains(AnalysisTool.tableHelp) == true)
        #expect(try results(["symmetry", "--in", file.path])[0].report.input.options.isEmpty)
        #expect(try results(["symmetry", "--in", file.path, "--half-turn", "opposite"])[0].report.input.options == ["half-turn": "opposite"])
        for wrong in [["symmetry", "--in", file.path, "--half-turn", "even"], ["symmetry", "--in", file.path, "--harmonic", "3"], ["symmetry", "--sample", "a", "--in", file.path],
                      ["symmetry", "--sample", "a", "--half-turn", "same"], ["fold"], ["symmetry"], ["list", "all"], ["symmetry", "--points", "0:1"]] {
            #expect(throws: (any Error).self, "\(wrong)") { try run(wrong) }
        }
    }
}
