import Foundation
import SpinLabCore

/// `--inbox-agent tool …`: the analysis tools beside the screening engine. Each is a calculation of its own with a fixed input
/// and output; this command reads the words, runs the tool and keeps its result under the result's id.
/// Without a tool name it lists the tools; `tool <name> --help` prints the tool's own help.
enum AnalysisToolCommand {
    static let usage = "--inbox-agent tool symmetry --points '<angle>:<value>[±<error>], …' [--error <e>] | --in <points.json> | --result <id>, each with [--out <file>]; or tool symmetry --help"

    /// Exit code: 0 the answer was calculated (also "cannot judge"), 1 a kept result comes out differently today.
    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["symmetry"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "tool needs an action" : "Unknown tool action \(action)") + ". Tools: symmetry (\(SymmetryTool.question)) Usage: \(usage)")
        }
        let words = try StrictArguments.parse(arguments, after: index, values: ["--points", "--in", "--error", "--result", "--out"], flags: ["--help"], usage: usage)
        if words.has("--help") { return (SymmetryTool.help, 0) }
        guard ["--points", "--in", "--result"].filter({ words[$0] != nil }).count == 1, words["--error"] == nil || words["--points"] != nil else {
            throw AppError.validation("tool symmetry needs one of --points, --in and --result; --error goes with --points. Usage: \(usage)")
        }
        let output = try InboxAgentCommandLine.outputFile(words, outside: nil, environment: environment)
        let store = environment.toolResultsFolder.map { AnalysisToolResults(folder: $0) } ?? AnalysisToolResults()

        let report: SymmetryReport
        var exitCode: Int32 = 0
        if let id = words["--result"] {
            let kept = try store.load(id)
            report = try SymmetryTool.run(kept.input)
            exitCode = report == kept ? 0 : 1
        } else {
            report = try SymmetryTool.run(input(words))
        }
        try store.keep(report)
        let data = try AnalysisToolResults.encode(report)
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }

    private static func input(_ words: StrictArguments) throws -> SymmetryInput {
        if let path = words["--in"] {
            return try JSONDecoder().decode(SymmetryInput.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        }
        let error = try words["--error"].map { word -> Double in
            guard let value = Double(word) else { throw AppError.validation("--error takes a number, not \(word)") }
            return value
        }
        return try SymmetryInput.parse(words["--points"] ?? "", commonError: error)
    }
}
