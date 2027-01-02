// Headless read-only `--inbox-agent library query | export-table | raw-file` commands (#1012 Stage 1).
import Foundation
import SpinLabCore

enum LibraryReadCommand {
    static let usage = "--inbox-agent library query [--sample <name, uid or batch,…>] [--workflow <id>] [--library <folder>] [--out <file.json>]; "
        + "or library export-table --dataset <id> --out <folder> [--library <folder>]; "
        + "or library raw-file --source <id> --out <file> [--library <folder>]"

    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["query", "export-table", "raw-file"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "library needs an action" : "Unknown library action \(action)") + ". Usage: \(usage)")
        }
        let allowed: Set<String>
        switch action {
        case "query": allowed = ["--sample", "--workflow", "--library", "--out"]
        case "export-table": allowed = ["--dataset", "--library", "--out"]
        case "raw-file": allowed = ["--source", "--library", "--out"]
        default: allowed = []
        }
        let words = try StrictArguments.parse(arguments, after: index, values: allowed, usage: usage)
        let (libraryRoot, output) = try InboxAgentCommandLine.libraryAndOutput(
            of: "library", words: words, writes: false, environment: environment
        )
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: libraryRoot) else {
            throw AppError.validation("library reads a SpinLab V2 Library only")
        }
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        switch action {
        case "query":
            let samples = (words["--sample"] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let report = try LibraryReadOnlyQuery.run(
                sampleFilters: samples, workflowFilter: words["--workflow"], rootURL: libraryRoot, service: service
            )
            let data = try encoder.encode(report)
            guard let output else { return (String(decoding: data, as: UTF8.self), 0) }
            try data.write(to: output, options: .atomic)
            return (nil, 0)

        case "export-table":
            guard let datasetID = words["--dataset"], !datasetID.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw AppError.validation("library export-table needs --dataset <id>. Usage: \(usage)")
            }
            guard let output else {
                throw AppError.validation("library export-table needs --out <folder>. Usage: \(usage)")
            }
            let folderURL = URL(fileURLWithPath: output.path, isDirectory: true)
            if InboxAgentArchivePlanner.isInside(folderURL, of: libraryRoot) || InboxAgentArchivePlanner.isInside(libraryRoot, of: folderURL) {
                throw AppError.validation("--out and the Library may not contain each other")
            }
            let report = try LibraryReadOnlyTableExport.run(
                datasetID: datasetID, outputFolder: folderURL, rootURL: libraryRoot, service: service
            )
            return (String(decoding: try encoder.encode(report), as: UTF8.self), 0)

        case "raw-file":
            guard let sourceID = words["--source"], !sourceID.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw AppError.validation("library raw-file needs --source <id>. Usage: \(usage)")
            }
            guard let output else {
                throw AppError.validation("library raw-file needs --out <file>. Usage: \(usage)")
            }
            let receipt = try LibraryReadOnlyRawFile.run(
                sourceID: sourceID, outputFile: output, rootURL: libraryRoot, service: service
            )
            return (String(decoding: try encoder.encode(receipt), as: UTF8.self), 0)

        default:
            throw AppError.validation("Unknown library action \(action). Usage: \(usage)")
        }
    }
}
