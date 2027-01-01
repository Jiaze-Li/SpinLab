import Foundation
import SpinLabCore

/// `--inbox-agent raw-plots draw | list`: the raw-value plots of a V2 Library.
enum RawPlotCommand {
    static let usage = "--inbox-agent raw-plots draw --all | --sample <uid,…> | --source <id,…> | list | table [--sample <uid,…>], each with [--library <folder>] (needed by draw) [--out <file>]"

    /// `draw` takes the Library's write lease and writes only the plots; `list` (every record)
    /// and `table` (the loops with ΔR, as CSV) only read. Exit code: 0 done, 1 when a
    /// stored file is damaged or could not be read or a selected ID names nothing, 3 when nothing was selected or the Library cannot be written now.
    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["draw", "list", "table"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "raw-plots needs an action" : "Unknown raw-plots action \(action)") + ". Usage: \(usage)")
        }
        let options: Set<String> = action == "draw" ? ["--sample", "--source", "--library", "--out"] : ["--sample", "--library", "--out"]
        let words = try StrictArguments.parse(arguments, after: index, values: options, flags: action == "draw" ? ["--all"] : [], usage: usage)
        let all = words.has("--all")
        func identifiers(_ name: String) -> Set<String>? {
            words[name].map { Set($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }
        }
        let selection = RawPlotRun.Selection(sampleUIDs: identifiers("--sample"), sourceIDs: identifiers("--source"))
        let isLimited = selection.sampleUIDs != nil || selection.sourceIDs != nil
        if action == "draw", all == isLimited {
            throw AppError.validation("raw-plots draw needs either --all or --sample / --source. Usage: \(usage)")
        }
        let (libraryRoot, output) = try InboxAgentCommandLine.libraryAndOutput(of: "raw-plots", words: words, writes: action == "draw", environment: environment)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data: Data
        var exitCode: Int32 = 0
        if action != "draw" {
            let records = try RawPlotStore(rootURL: libraryRoot).records().filter { selection.includes(sampleUID: $0.sampleUID, sourceID: $0.sourceID) }
                .sorted { ($0.sampleName, $0.fileName, $0.sourceID) < ($1.sampleName, $1.fileName, $1.sourceID) }
            data = action == "table" ? Data(RawPlotNumberTable.csv(records).utf8) : try encoder.encode(records)
        } else {
            try InboxAgentCommandLine.removeEarlierResult(at: output)
            let report = try draw(selection, libraryRoot: libraryRoot, lease: environment.lease)
            exitCode = ["done": 0, "partial": 1][report.state] ?? 3
            data = try encoder.encode(report)
        }
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }

    static func draw(_ selection: RawPlotRun.Selection, libraryRoot: URL, lease: LibraryWriteLease, holder: LibraryWriteLease.Holder = .app) throws -> RawPlotRun.Report {
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: libraryRoot) else {
            return .init(state: "refused", detail: "Only a SpinLab V2 Library can keep raw plots.")
        }
        let borrowed = lease.holdsWritableLease(for: libraryRoot)
        if borrowed, let reason = LibraryOpenGuard.blockReason(rootURL: libraryRoot) {
            return .init(state: "readOnly", detail: reason)
        }
        let state = borrowed ? lease.state : LibraryOpenGuard.acquire(lease, rootURL: libraryRoot, as: holder)
        defer { if !borrowed { lease.release() } }
        guard case .writable = state else {
            guard case let .readOnly(reason) = state else { return .init(state: "readOnly", detail: "The Library could not be opened for writing.") }
            return .init(state: "readOnly", detail: "\(reason). Close SpinLab, or open another Library in it, then run again.")
        }
        let service = LibraryAssetService(libraryStore: LibraryStore())
        service.writeLease = lease
        return try RawPlotRun.run(selection: selection, rootURL: libraryRoot, service: service, lease: lease)
    }
}
