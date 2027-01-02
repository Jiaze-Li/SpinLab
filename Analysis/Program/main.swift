import AnalysisFramework
import AnalysisList
import Foundation

/// Everything a stranger needs to write a table, as it stands in INPUT.md.
let manual = (["# What the analyses take", "Made from what each analysis asks for (`analyze manual`). Do not edit.", AnalysisTable.specification]
    + analyses.map { "## \($0.name)\n\n```\n\($0.manual)\n```" }).joined(separator: "\n\n")

/// The analyses for anybody, with or without SpinLab. It knows none of them by name.
func run(_ words: [String]) throws -> String {
    let usage = """
    analyze                              this list
    analyze <analysis>                   what it answers, the table it takes, an example, the source of its method
    analyze <analysis> <table.csv>       the report; `-` reads the table from standard input, --json gives it for a program

    \(analyses.map { "\($0.name) (\($0.title)): \($0.answers)" }.joined(separator: "\n"))

    \(AnalysisTable.specification)
    """
    guard let name = words.first else { return usage }
    if words == ["manual"] { return manual }
    guard let analysis = analyses.first(where: { $0.name == name }) else { throw AnalysisRefusal("There is no analysis \(name).\n\n\(usage)") }
    guard words.count > 1 else { return "\(analysis.manual)\n\n\(AnalysisTable.specification)" }
    guard words.count == 2 || words.dropFirst(2) == ["--json"] else { throw AnalysisRefusal("Too many words.\n\n\(usage)") }
    let data = words[1] == "-" ? FileHandle.standardInput.readDataToEndOfFile() : FileManager.default.contents(atPath: words[1])
    guard let data, let text = String(data: data, encoding: .utf8) else { throw AnalysisRefusal("\(words[1]) cannot be read as text") }
    let outcome = try analysis.run(AnalysisTable(csv: text))
    guard words.count > 2 else { return outcome.text }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(outcome), as: UTF8.self)
}

do { print(try run(Array(CommandLine.arguments.dropFirst()))) } catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
