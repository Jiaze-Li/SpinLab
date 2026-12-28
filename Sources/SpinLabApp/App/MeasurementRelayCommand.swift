import Foundation
import SpinLabCore

/// `--inbox-agent relay on | off | status | run`: the relay's switch, its record, and one folder moved on right now.
enum MeasurementRelayCommand {
    static let usage = "--inbox-agent relay on --watch <folder> --library <folder> | off --library <folder> | status | run --folder <name> --library <folder> [--answers <answers.json>], each with [--out <file>]"

    /// Exit code: 0 done, 3 when `run` could not start now (the folder has not settled yet, or the Library is open elsewhere), 4 when the folder stopped.
    static func run(
        arguments: [String], environment: InboxAgentCommandLine.Environment, relay: MeasurementRelay? = nil, now: Date = Date()
    ) throws -> (output: String?, exitCode: Int32) {
        let index = InboxAgentCommandLine.commandIndex(arguments) + 1
        let action = arguments.indices.contains(index) ? arguments[index] : ""
        guard ["on", "off", "status", "run"].contains(action) else {
            throw AppError.validation((action.isEmpty ? "relay needs an action" : "Unknown relay action \(action)") + ". Usage: \(usage)")
        }
        let allowed: Set<String> = ["on": ["--watch", "--library", "--out"], "off": ["--library", "--out"], "run": ["--folder", "--answers", "--library", "--out"]][action] ?? ["--out"]
        let words = try StrictArguments.parse(arguments, after: index, values: allowed, usage: usage)
        let relay = relay ?? MeasurementRelay(lease: environment.lease, makeService: environment.makeService, workflowDefinitions: environment.workflowDefinitions, configureRules: environment.configureRules)
        let (libraryRoot, output) = try InboxAgentCommandLine.libraryAndOutput(of: "relay \(action)", words: words, writes: action != "status", environment: environment)
        if action == "on" || action == "off" { try InboxAgentCommandLine.requireChosenLibrary(of: "relay \(action)", words: words, environment: environment) }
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
            record = try relay.store.mutate { fresh in
                fresh.watchFolder = watch.path
                return fresh
            }
        case "off":
            record = try relay.store.mutate { fresh in
                fresh.watchFolder = nil
                return fresh
            }
        case "run":
            guard let name = words["--folder"], let watch = record.watchFolder else {
                throw AppError.validation("relay run needs --folder <name> and a watched folder (relay on). Usage: \(usage)")
            }
            guard let folder = try MeasurementRelay.batchFolders(in: URL(fileURLWithPath: watch, isDirectory: true)).first(where: { $0.lastPathComponent == name }) else {
                throw AppError.validation("The watched folder has no measurement folder named \(name) (a name starts with its date)")
            }
            let signature = try MeasurementRelay.signature(of: folder)
            let known = record.batches[name].flatMap { $0.signature == signature ? $0 : nil }
            let answers = try words["--answers"].map(InboxAgentCommandLine.answers) ?? known?.answers
            var batch: MeasurementRelay.Batch
            if let known, now.timeIntervalSince(known.seenAt) >= MeasurementRelay.quietDelay {
                batch = relay.move(
                    folder, signature: signature, libraryRoot: libraryRoot,
                    archiveRoots: ArchiveRootSettings.urls(environment.settingsStore.load()), answers: answers, now: now
                )
                batch.seenAt = known.seenAt
            } else {
                // A copy may still be under way, whoever asks: half a file must never reach the archive.
                batch = known ?? .init(signature: signature, seenAt: now, state: "settling")
                batch.answers = answers
            }
            record = try relay.store.mutate { fresh in
                fresh.batches[name] = batch
                return fresh
            }
            exitCode = ["done": 0, "waiting": 3, "settling": 3][batch.state] ?? 4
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
