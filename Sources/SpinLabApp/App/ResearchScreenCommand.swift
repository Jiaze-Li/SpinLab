import Foundation
import SpinLabCore

/// What `topics screen` prints: one round of a screening task, for the agent to look at.
struct ResearchScreenRound: Codable {
    var schema = "spinlab.research-screen/v1"
    var topicID: String
    var task: String
    /// The researcher's words, from the Research Plan.
    var question: String
    var round: Int
    var result: ScreeningSummary
    var next: [String]
}

/// `topics screen` and `topics screen-approve` (#1115): a screening task of a Research Topic. SpinLab screens and shows the
/// result; the agent may change the conditions, with a reason, and look again; once it approves, SpinLab itself publishes
/// the result it showed last. A type of its own so the agent command line stays small.
enum ResearchScreenCommand {
    static let usage = "--inbox-agent topics screen --topic <id> --task <label> --where '<conditions>' [--reason '<why changed>'] | screen-approve --topic <id> --task <label>, each with --library <folder> [--out <file>]"

    private struct Context {
        var topic: ResearchTopicShow
        var plan: ResearchPlanStore.Snapshot
        var task: ScreeningTask
        var service: ResearchTopicService
        var store: ScreeningTaskStore
        var rounds: ScreeningTaskRounds?
        var output: URL?
    }

    static func run(action: String, arguments: [String], index: Int, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let own: Set<String> = action == "screen" ? ["--where", "--reason"] : []
        let words = try StrictArguments.parse(arguments, after: index, values: own.union(["--topic", "--task", "--library", "--out"]), usage: usage)
        guard let topicID = words["--topic"], let label = words["--task"] else { throw AppError.validation("topics \(action) needs --topic and --task. Usage: \(usage)") }
        let (root, output) = try InboxAgentCommandLine.libraryAndOutput(of: "topics \(action)", words: words, writes: true, environment: environment)
        let service = ResearchTopicService(rootURL: root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: environment.lease)
        if let reason = service.layoutRefusal() { throw AppError.validation(reason) }
        guard let topic = try service.show(topicID: topicID) else { throw AppError.validation("Topic \(topicID) does not exist in this Library") }
        let plan = try ResearchPlanStore(rootURL: root).read()
        let task = try ScreeningTask.named(label, inPlan: plan.markdown)
        let store = ScreeningTaskStore(runs: environment.screeningFolder.map { ScreeningStore(folder: $0) } ?? ScreeningStore())
        // Rounds for another wording of the question are not rounds of this one.
        let rounds = try store.load(topicID: topicID, task: task).flatMap { $0.task == task ? $0 : nil }
        let context = Context(topic: topic, plan: plan, task: task, service: service, store: store, rounds: rounds, output: output)
        return action == "screen" ? try screen(context, words: words) : try approve(context, environment: environment)
    }

    private static func screen(_ context: Context, words: StrictArguments) throws -> (output: String?, exitCode: Int32) {
        var rounds = context.rounds.flatMap { $0.publishedUpdateID == nil ? $0 : nil } ?? ScreeningTaskRounds(topicID: context.topic.topic.id, task: context.task)
        guard let conditions = words["--where"] else {
            throw AppError.validation("topics screen needs --where. Conditions: \(ScreeningConditions.usage()). Usage: \(usage)")
        }
        guard rounds.rounds.isEmpty || words["--reason"] != nil else {
            throw AppError.validation("This is round \(rounds.rounds.count + 1) of task \(context.task.label): say with --reason why the conditions are changed; it is published with the result")
        }
        let (root, service) = (context.service.rootURL, context.service.assets)
        let fresh = try ScreeningRun.run(question: conditions, sampleUIDs: [], rootURL: root, service: service)
        guard fresh.state != "nothingToScreen" else { throw AppError.validation("This Library has no 3ω measurement to screen") }
        let report = try context.store.runs.save(fresh, rootURL: root, service: service)
        rounds.add(report, reason: rounds.rounds.isEmpty ? nil : words["--reason"], at: ISO8601DateFormatter().string(from: Date()))
        try context.store.save(rounds)
        let page = context.store.runs.runFolder(report.id).appending(path: "index.html")
        let shown = ResearchScreenRound(
            topicID: rounds.topicID, task: context.task.label, question: context.task.question, round: rounds.rounds.count,
            result: ScreeningSummary(report, page: page).withoutRun,
            next: ["Check that the conditions ask the question above and that the numbers of each match agree with it.",
                   "If not, run topics screen again with other conditions and --reason. If a condition is missing, say so and stop.",
                   "If yes, run topics screen-approve: SpinLab publishes this result with every round."]
        )
        return try answer(ScreeningRun.encode(shown), exitCode: report.state == "partial" ? 1 : 0, output: context.output)
    }

    private static func approve(_ context: Context, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        guard var rounds = context.rounds, let last = rounds.rounds.last else {
            throw AppError.validation("Nothing was shown for task \(context.task.label) as the plan asks it now. Run topics screen first")
        }
        func send(_ saved: ResearchSaveResult, _ result: ResearchSubmitResult) throws -> (output: String?, exitCode: Int32) {
            try ResearchSubmitCommand.send(saved, keptLocal: false, result: result, service: context.service, environment: environment, output: context.output)
        }
        // Approved before: nothing is saved twice, and sending is finished when it was not.
        if let done = rounds.publishedUpdateID, context.topic.topic.updateIDs.contains(done) {
            return try send(.init(state: "alreadyStored", topicID: rounds.topicID, updateID: done, writer: "command"), .init(state: "notSaved", step: "save"))
        }
        let (root, service) = (context.service.rootURL, context.service.assets)
        let now = try ScreeningRun.run(question: last.shown.conditions, sampleUIDs: [], rootURL: root, service: service)
        guard now.id == last.run else {
            throw AppError.validation("The data changed since this result was shown. Nothing was published. Run topics screen again and look at the new result")
        }

        var result = ResearchSubmitResult(state: "notSaved", step: "figures")
        let work = FileManager.default.temporaryDirectory.appending(path: "spinlab-screen-approve-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: work) }
        let wanted = Set(now.matches.flatMap(\.groups).filter { $0.verdict == .yes }.flatMap(\.values).map(\.datasetID)).sorted()
        var drawn: (set: ResearchFigureSet, folder: URL)?
        if !wanted.isEmpty {
            let run = try ResearchSubmitCommand.drawFigures(
                selection: .init(datasetIDs: wanted), request: try ThreeOmegaStandardFigureRun.parseRequest(views: nil, with: nil, offset: nil),
                parameters: ["views": "default", "with": "none", "offset": "default"], libraryRoot: root, service: context.service,
                into: work.appending(path: "figures-run", directoryHint: .isDirectory)
            )
            drawn = (run.set, run.folder)
            result.analysis = run.report.state
        }
        let screening = rounds.published(now, figures: drawn?.set.figures ?? [], measured: try context.service.screenedDatasets())
        let saved = try InboxAgentCommandLine.saveResearch(
            draft: draft(screening, context: context), figures: drawn?.folder, libraryRoot: root, service: context.service, environment: environment
        )
        if ["saved", "alreadyStored"].contains(saved.state) {
            rounds.publishedUpdateID = saved.updateID
            try context.store.save(rounds)
        }
        return try send(saved, result)
    }

    /// SpinLab writes every word of it. The synthesis is the one of the update before, so the topic's judgement stays as it is.
    private static func draft(_ screening: ResearchScreening, context: Context) -> ResearchDraft {
        let names = screening.matches.map(\.sample)
        let list = names.isEmpty ? "" : ": " + names.prefix(8).joined(separator: ", ") + (names.count > 8 ? " and \(names.count - 8) more" : "")
        let total = names.count + screening.cannotJudge.count + screening.nonMatches
        return ResearchDraft(
            topic: .init(id: context.topic.topic.id, title: nil, question: nil), kind: .recomputation,
            title: "Screening \(screening.task): \(screening.question)",
            summary: "\(names.count) of \(total) Samples match\(list). \(screening.cannotJudge.count) cannot be judged. An AI checked this result; the researcher has not.",
            author: .init(kind: "spinlab", name: "SpinLab screening, approved by an AI"), claims: [],
            synthesis: context.topic.updates.last?.synthesis ?? .init(), evidence: [], planRevision: context.plan.revision, screening: screening
        )
    }

    private static func answer(_ data: Data, exitCode: Int32, output: URL?) throws -> (output: String?, exitCode: Int32) {
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }
}
