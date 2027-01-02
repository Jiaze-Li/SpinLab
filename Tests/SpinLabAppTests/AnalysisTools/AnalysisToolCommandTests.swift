import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// `tool symmetry` as an agent calls it, and that the tools stay on their own.
@Suite("Analysis tool command")
struct AnalysisToolCommandTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "tool-results-\(UUID().uuidString)", directoryHint: .isDirectory)

    func run(_ words: [String]) throws -> (output: String?, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.isolation = nil
        environment.toolResultsFolder = folder
        environment.configureRules = { Issue.record("An analysis tool needs no Rules Book"); return "" }
        environment.makeService = { fatalError("An analysis tool reads no Library") }
        return try InboxAgentCommandLine.run(command: "tool", arguments: ["SpinLab", "--inbox-agent", "tool"] + words, environment: environment)
    }

    func report(_ words: [String]) throws -> SymmetryReport {
        try JSONDecoder().decode(SymmetryReport.self, from: Data(try #require(try run(words).output).utf8))
    }

    @Test("Points give a report with an id, and the id gives the same report again")
    func resultByID() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try report(["symmetry", "--points", "0:100, 120:90, 240:110, 60:60, 180:70, 300:45", "--error", "10"])
        #expect(first.fold == 3 && first.summary.first?.hasPrefix("结论：3 重") == true)
        #expect(try report(["symmetry", "--result", first.id]) == first)
        // A kept answer somebody changed is not repeated but calculated again, and the exit code says so.
        let file = folder.appending(path: "\(first.id).json")
        try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\"fold\" : 3", with: "\"fold\" : 4").write(to: file, atomically: true, encoding: .utf8)
        let again = try run(["symmetry", "--result", first.id])
        #expect(again.exitCode == 1)
        #expect(try JSONDecoder().decode(SymmetryReport.self, from: Data((again.output ?? "").utf8)) == first)
        #expect(throws: AppError.self) { try run(["symmetry", "--result", "sym-00000000"]) }
    }

    @Test("A file of points is read, and wrong words are refused with the usage")
    func words() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "points.json")
        try #"{"points":[{"angleDeg":0,"value":1,"source":"ds-1"},{"angleDeg":30,"value":2}]}"#.write(to: file, atomically: true, encoding: .utf8)
        #expect(try report(["symmetry", "--in", file.path]).input.points.first?.source == "ds-1")
        #expect(try run(["symmetry", "--help"]).output?.hasSuffix(SymmetryTool.help) == true)
        // Nothing is assumed about half a turn; who knows it says so.
        #expect(try report(["symmetry", "--points", "0:1, 30:2"]).input.halfTurn == nil)
        #expect(try report(["symmetry", "--points", "0:1, 30:2", "--half-turn", "opposite"]).input.halfTurn == .opposite)
        try #"{"halfTurn":"same","points":[{"angleDeg":0,"value":1,"device":"a"},{"angleDeg":180,"value":2,"device":"b"}]}"#.write(to: file, atomically: true, encoding: .utf8)
        let read = try report(["symmetry", "--in", file.path])
        #expect(read.input.halfTurn == .same && read.angles == 1 && read.input.points.map(\.device) == ["a", "b"])
        for wrong in [["symmetry", "--points", "0:1", "--half-turn", "even"], ["symmetry", "--in", file.path, "--half-turn", "same"],
                      ["symmetry", "--points", "0:1", "--harmonic", "3"], ["symmetry", "--sample", "a", "--points", "0:1"], [], ["fold"], ["symmetry"], ["symmetry", "--points", "0:1", "--in", "x"], ["symmetry", "--in", "x", "--error", "1"]] {
            #expect(throws: AppError.self, "\(wrong)") { try run(wrong) }
        }
    }

    /// The names a source file uses, without comments and strings.
    private func names(_ file: URL) throws -> Set<String> {
        var text = try String(contentsOf: file, encoding: .utf8)
        for pattern in [#"//[^\n]*"#, #""""[\s\S]*?""""#, #""(\\.|[^"\\\n])*""#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return Set(text.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init))
    }

    @Test("A tool uses nothing of SpinLab, and SpinLab uses only its entry, input and report")
    func standsAlone() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources", directoryHint: .isDirectory)
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        // `Results` keeps the answers of all tools and is part of SpinLab; every other folder is a tool.
        func inside(_ file: URL) -> Bool { file.path.contains("/Workbench/AnalysisTools/") && !file.path.contains("/AnalysisTools/Results/") }
        func declared(_ files: [URL]) throws -> Set<String> {
            let pattern = try Regex(#"(?m)^(?:package |public |private |fileprivate |final |indirect |@\w+ )*(?:struct|class|enum|actor|protocol|typealias) (\w+)"#, as: (Substring, Substring).self)
            return Set(try files.flatMap { try String(contentsOf: $0, encoding: .utf8).matches(of: pattern).map { String($0.output.1) } })
        }
        let tools = files.filter(inside), others = files.filter { !inside($0) }
        #expect(tools.count > 5 && others.count > 500)
        let foreign = try declared(others), own = try declared(tools)
        for file in tools {
            #expect(try names(file).intersection(foreign).isEmpty, "\(file.lastPathComponent) uses another part of SpinLab")
            let imports = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { $0.hasPrefix("import ") }
            #expect(Set(imports).isSubset(of: ["import Foundation", "import CryptoKit"]), "\(file.lastPathComponent)")
        }
        let entry: Set = ["SymmetryTool", "SymmetryInput", "SymmetryReport", "CompareTool", "CompareInput", "CompareReport"]
        #expect(own.isSuperset(of: entry))
        for file in others {
            #expect(try names(file).intersection(own).isSubset(of: entry), "\(file.lastPathComponent) reaches into a tool")
        }
    }
}
