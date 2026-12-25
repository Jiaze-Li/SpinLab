import Foundation
import SpinLabCore

/// `--inbox-agent relay on | off | status | run`: the relay's switch, its record, and one folder moved on right now.
enum MeasurementRelayCommand {
    static let usage = "--inbox-agent relay on --watch <folder> | off | status | run --folder <name> [--library <folder>], each with [--out <file>]"

    /// Exit code: 0 done, 3 when `run` could not start now (the Library is open elsewhere), 4 when the folder stopped.
    static func run(
        arguments: [String], environment: InboxAgentCommandLine.Environment, relay: MeasurementRelay? = nil, now: Date = Date()
    ) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["on", "off", "status", "run"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "relay needs an action" : "Unknown relay action \(action)") + ". Usage: \(usage)")
        }
        let allowed: Set<String> = ["on": ["--watch", "--out"], "run": ["--folder", "--library", "--out"]][action] ?? ["--out"]
        let words = try InboxAgentArguments.parse(arguments, after: index, values: allowed, usage: usage)
        let relay = relay ?? MeasurementRelay(lease: environment.lease, makeService: environment.makeService, workflowDefinitions: environment.workflowDefinitions, configureRules: environment.configureRules)
        let (libraryRoot, output) = try InboxAgentCommandLine.libraryAndOutput(of: "relay", words: words, environment: environment)
        var record = try relay.store.load()
        var exitCode: Int32 = 0
        switch action {
        case "on":
            guard let path = words["--watch"] else { throw AppError.validation("relay on needs --watch <folder>. Usage: \(usage)") }
            let watch = URL(fileURLWithPath: path, isDirectory: true)
            if let isolation = environment.isolation, !isolation.authorizes(watch) {
                throw AppError.validation("Isolated test mode: --watch must be inside the isolated folders")
            }
            guard !InboxAgentArchivePlanner.isInside(watch, of: libraryRoot) else { throw AppError.validation("--watch may not be inside the Library") }
            _ = try MeasurementRelay.batchFolders(in: watch)
            record.watchFolder = watch.path
            try relay.store.save(record)
        case "off":
            record.watchFolder = nil
            try relay.store.save(record)
        case "run":
            guard let name = words["--folder"], let watch = record.watchFolder else {
                throw AppError.validation("relay run needs --folder <name> and a watched folder (relay on). Usage: \(usage)")
            }
            guard let folder = try MeasurementRelay.batchFolders(in: URL(fileURLWithPath: watch, isDirectory: true)).first(where: { $0.lastPathComponent == name }) else {
                throw AppError.validation("The watched folder has no measurement folder named \(name) (a name starts with its date)")
            }
            let batch = relay.move(
                folder, signature: try MeasurementRelay.signature(of: folder), libraryRoot: libraryRoot,
                archiveRoots: ArchiveRootSettings.urls(environment.settingsStore.load()), now: now
            )
            record.batches[name] = batch
            try relay.store.save(record)
            exitCode = ["done": 0, "waiting": 3][batch.state] ?? 4
            record.batches = [name: batch]
        default:
            break
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }
}
