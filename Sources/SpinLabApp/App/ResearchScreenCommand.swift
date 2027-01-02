import Foundation
import SpinLabCore
import SpinLabScreening

/// One round of a screening task, for the agent to look at: `topics screen` prints it with a `ScreeningDigest` and writes it
/// with the whole `ScreeningSummary` to `--out`.
struct ResearchScreenRound<Result: Codable>: Codable {
    var schema: String
    var topicID: String
    var task: String
    /// The researcher's words, from the Research Plan.
    var question: String
    /// The researcher's conditions, from the Research Plan; nil when it gives none.
    var rule: String?
    var round: Int
    /// What is different from the result published last; nil when this is the first one of the task.
    var changes: ScreeningChanges?
    var result: Result
    var next: [String]
}

/// `topics screen` and the approval in `topics submit --approve` (#1115): a screening task of a Research Topic. SpinLab screens
/// and shows the result; the agent may change the conditions, with a reason, and look again; once it approves, SpinLab itself
/// publishes the result it showed last. A type of its own so the agent command line stays small.
enum ResearchScreenCommand {
    static let usage = "--inbox-agent topics screen --topic <id> --task <label> [--where '<conditions>' --reason '<why not the rule>'] | --detail <sample,…> [--temperature <K>], each with --library <folder> [--out <file>]"

    private struct Context {
        var topic: ResearchTopicShow
        var plan: ResearchPlanStore.Snapshot
        var task: ScreeningTask
        var service: ResearchTopicService
        var store: ScreeningTaskStore
        var rounds: ScreeningTaskRounds?
        var output: URL?
    }

    static func run(arguments: [String], index: Int, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let words = try StrictArguments.parse(arguments, after: index, values: ["--where", "--reason", "--detail", "--temperature", "--topic", "--task", "--library", "--out"], usage: usage)
        guard let topicID = words["--topic"], let label = words["--task"] else { throw AppError.validation("topics screen needs --topic and --task. Usage: \(usage)") }
        let (root, output) = try InboxAgentCommandLine.libraryAndOutput(of: "topics screen", words: words, writes: true, environment: environment)
        let service = ResearchTopicService(rootURL: root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: environment.lease)
        if let reason = service.layoutRefusal() { throw AppError.validation(reason) }
        let context = try context(of: label, topicID: topicID, service: service, environment: environment, output: output)
        if let names = words["--detail"] {
            guard words["--where"] == nil, words["--reason"] == nil else { throw AppError.validation("--detail shows the result shown last, so it takes no conditions. Usage: \(usage)") }
            guard let last = context.rounds?.rounds.last else { throw AppError.validation("Nothing was shown for task \(label) as the plan asks it now. Run topics screen without --detail first") }
            let detail = try AnalyzeScreenCommand.detail(of: context.store.runs.load(last.run), names: names, temperature: words["--temperature"], store: context.store.runs)
            return try answer(ScreeningRun.encode(detail.withoutRun), exitCode: 0, output: output)
        }
        guard words["--temperature"] == nil else { throw AppError.validation("--temperature goes with --detail. Usage: \(usage)") }
        // What is screened is saved next: when the app that has the Library open would not take it, that is said before the work.
        if let reason = try ResearchSubmitCommand.appObstacle(libraryRoot: root, environment: environment) { throw AppError.state(reason) }
        return try screen(context, words: words, progress: AgentProgress(AnalyzeScreenCommand.steps, write: environment.progress))
    }

    private static func context(
        of label: String, topicID: String, service: ResearchTopicService, environment: InboxAgentCommandLine.Environment, output: URL? = nil
    ) throws -> Context {
        guard let topic = try service.show(topicID: topicID) else { throw AppError.validation("Topic \(topicID) does not exist in this Library") }
        let plan = try ResearchPlanStore(rootURL: service.rootURL).read()
        let task = try ScreeningTask.named(label, inPlan: plan.markdown)
        try checkTopic(of: task, topic: topic.topic, service: service)
        let store = ScreeningTaskStore(runs: environment.screeningFolder.map { ScreeningStore(folder: $0) } ?? ScreeningStore())
        // Rounds for another wording of the question are not rounds of this one.
        let rounds = try store.load(topicID: topicID, task: task).flatMap { $0.task == task ? $0 : nil }
        return Context(topic: topic, plan: plan, task: task, service: service, store: store, rounds: rounds, output: output)
    }

    private static func screen(_ context: Context, words: StrictArguments, progress: AgentProgress) throws -> (output: String?, exitCode: Int32) {
        var rounds = context.rounds.flatMap { $0.publishedUpdateID == nil ? $0 : nil } ?? ScreeningTaskRounds(topicID: context.topic.topic.id, task: context.task)
        let task = context.task
        guard let conditions = words["--where"] ?? task.rule else {
            throw AppError.validation("The Research Plan gives task \(task.label) no rule, so topics screen needs --where. Conditions: \(ScreeningEngine.conditions). Usage: \(usage)")
        }
        if let rule = task.rule {
            do { try ScreeningEngine.check(question: rule) } catch {
                throw AppError.validation("The rule of task \(task.label) in the Research Plan cannot be read: \(rule). Only the researcher can correct it; tell them and stop. (\(error.localizedDescription))")
            }
        }
        // The researcher's rule needs no reason. Anything else says why it is not the rule, or why it changed.
        let usesRule = task.rule != nil && task.isRule(conditions)
        guard usesRule || words["--reason"] != nil || (task.rule == nil && rounds.rounds.isEmpty) else {
            throw AppError.validation(task.rule.map { "The researcher's rule for task \(task.label) is \($0). Leave --where out to use it, or say with --reason why other conditions are needed; it is published with the result" }
                ?? "This is round \(rounds.rounds.count + 1) of task \(task.label): say with --reason why the conditions are changed; it is published with the result")
        }
        let (root, service) = (context.service.rootURL, context.service.assets)
        // When the work ends in an error, the answer of an earlier round may not stand there as this one.
        try InboxAgentCommandLine.removeEarlierResult(at: context.output)
        progress.begin("calculate")
        let fresh = try ScreeningRun.run(question: conditions, sampleUIDs: [], rootURL: root, service: service, counting: progress.count)
        guard fresh.state != "nothingToScreen" else { throw AppError.validation("This Library has no 3ω measurement to screen") }
        // Sealed as they are drawn, the figures can be published later without drawing them again.
        progress.begin("figures")
        let report = try context.store.runs.save(
            fresh, draw: { try ScreeningRun.draw(&$0, into: $1, rootURL: root, service: service, counting: progress.count) },
            seal: { _ = try ResearchSubmitCommand.seal($0, parameters: figureParameters, keyURL: context.service.figureSealKeyURL) }
        )
        rounds.add(report, reason: words["--reason"], at: ISO8601DateFormatter().string(from: Date()))
        try context.store.save(rounds)
        let page = context.store.runs.runFolder(report.id).appending(path: "index.html")
        let changes = newestResult(of: task, in: context.topic.updates).flatMap { update in
            ScreeningChanges(report, since: update, status: context.topic.screenings?.first { $0.updateID == update.id })
        }
        let detail = "topics screen --topic \(rounds.topicID) --task \(task.label) --detail <sample,…> [--temperature <K>]"
        let next = ["Check that the conditions ask the question above and that the numbers of each match agree with it. \(detail) gives every angle and Dataset of a Sample without screening again.",
                   "If not, run topics screen again with other conditions and --reason. If a condition is missing, say so and stop.",
                   "If yes, write the draft of the analysis from these numbers and Datasets and run topics submit --draft <draft.json> --approve \(task.label): SpinLab publishes this result with every round and the analysis at once. Without an analysis: topics submit --approve \(task.label) --topic \(rounds.topicID)."]
        func shown<Result: Codable>(_ result: Result, schema: String) throws -> Data {
            try ScreeningRun.encode(ResearchScreenRound(
                schema: schema, topicID: rounds.topicID, task: task.label, question: task.question, rule: task.rule, round: rounds.rounds.count,
                changes: changes, result: result, next: next
            ))
        }
        if let output = context.output {
            try shown(ScreeningSummary(report, page: page).withoutRun, schema: "spinlab.research-screen/v1").write(to: output, options: .atomic)
        }
        let digest = try shown(ScreeningDigest(report, page: nil, more: detail), schema: "spinlab.research-screen-digest/v1")
        return (String(decoding: digest, as: UTF8.self), report.state == "partial" ? 1 : 0)
    }

    private static let figureParameters = ["views": "default", "with": "none", "offset": "default"]

    /// The result SpinLab showed last for a task, as `topics submit --approve` publishes it.
    struct Approval {
        var topicID: String
        /// nil when it was saved before.
        var toSave: ResearchScreeningSave?
        /// Set when it was saved before.
        var published: String?
        /// As `ResearchSubmitResult.analysis`.
        var analysis = "notRun"
        fileprivate var rounds: ScreeningTaskRounds
        fileprivate var store: ScreeningTaskStore

        /// The next screening of the task starts a new list.
        func markPublished(_ updateID: String?) throws {
            guard toSave != nil, let updateID else { return }
            var rounds = rounds
            rounds.publishedUpdateID = updateID
            try store.save(rounds)
        }
    }

    /// Takes no list, no numbers and no text. SpinLab screens once more with the conditions it showed last: when the answer is
    /// another one now, nothing is approved. `work` is where the figures are drawn when those of the run are not there any more.
    static func approval(
        of label: String, topicID: String, service: ResearchTopicService, environment: InboxAgentCommandLine.Environment, work: URL,
        counting: ((Int, Int) -> Void)? = nil
    ) throws -> Approval {
        let context = try context(of: label, topicID: topicID, service: service, environment: environment)
        guard let rounds = context.rounds, let last = rounds.rounds.last else {
            throw AppError.validation("Nothing was shown for task \(context.task.label) as the plan asks it now. Run topics screen first")
        }
        if let done = rounds.publishedUpdateID, context.topic.topic.updateIDs.contains(done) {
            return Approval(topicID: topicID, published: done, rounds: rounds, store: context.store)
        }
        let now = try ScreeningRun.run(question: last.shown.conditions, sampleUIDs: [], rootURL: service.rootURL, service: service.assets, counting: counting)
        guard now.id == last.run else {
            throw AppError.validation("The answer is another one now: the data, or SpinLab itself, changed since this result was shown. Nothing was published. Run topics screen again and look at the new result")
        }
        let drawn = try figures(of: now, context: context, work: work)
        let screening = rounds.published(now, figures: drawn.figures, measured: try service.screenedDatasets())
        return Approval(
            topicID: topicID, toSave: .init(draft: draft(screening, context: context), figuresFolder: drawn.folder), analysis: drawn.analysis,
            rounds: rounds, store: context.store
        )
    }

    /// The figures of the matching groups: those drawn for the run while they carry SpinLab's seal, else drawn again.
    private static func figures(of report: ScreeningReport, context: Context, work: URL) throws -> (figures: [ResearchFigure], folder: URL?, analysis: String) {
        let wanted = Set(report.matches.flatMap(\.groups).filter { $0.verdict == .yes }.flatMap(\.values).map(\.datasetID)).sorted()
        guard !wanted.isEmpty else { return ([], nil, "notRun") }
        let shown = context.store.runs.figuresFolder(report.id)
        if let set = ResearchSubmitCommand.intactFigures(in: shown, keyURL: context.service.figureSealKeyURL) {
            let unread = set.inputs.failed > 0 || set.coverage.contains { [.readFailure, .ambiguous].contains($0.state) }
            return (set.figures, shown, unread ? "partial" : set.figures.isEmpty ? "nothingToDraw" : "done")
        }
        let run = try ResearchSubmitCommand.drawFigures(
            selection: .init(datasetIDs: wanted), request: try ThreeOmegaStandardFigureRun.parseRequest(views: nil, with: nil, offset: nil),
            parameters: figureParameters, libraryRoot: context.service.rootURL, service: context.service, into: work
        )
        return (run.set.figures, run.folder, run.report.state)
    }

    /// SpinLab writes every word of it. The synthesis is the one of the update before, so the topic's judgement stays as it is.
    /// A result the topic already has (a run that was cut off before it could note it) gives the draft of that update again, so
    /// that the save finds it instead of storing it twice.
    private static func draft(_ screening: ResearchScreening, context: Context) -> ResearchDraft {
        let stored = context.topic.updates.last { $0.screening == screening }
        let names = screening.matches.map(\.sample)
        let list = names.isEmpty ? "" : ": " + names.prefix(8).joined(separator: ", ") + (names.count > 8 ? " and \(names.count - 8) more" : "")
        let total = names.count + screening.cannotJudge.count + screening.nonMatches
        return ResearchDraft(
            topic: .init(id: context.topic.topic.id, title: nil, question: nil), kind: .recomputation,
            title: "Screening \(screening.task): \(screening.question)",
            summary: "\(names.count) of \(total) Samples match\(list). \(screening.cannotJudge.count) cannot be judged. An AI checked this result; the researcher has not.",
            author: .init(kind: "spinlab", name: "SpinLab screening, approved by an AI"), claims: [],
            synthesis: (stored ?? context.topic.updates.last)?.synthesis ?? .init(), evidence: [],
            planRevision: stored.map(\.planRevision) ?? context.plan.revision, screening: screening
        )
    }

    /// A task that names its topic is published there and nowhere else.
    private static func checkTopic(of task: ScreeningTask, topic: ResearchTopic, service: ResearchTopicService) throws {
        guard let name = task.topic else { return }
        let named = task.named(among: try service.list().topics.map { ($0.id, $0.title) })
        guard named == [topic.id] else {
            let found = named.isEmpty ? "no topic has that name" : "that is " + named.joined(separator: " or ")
            throw AppError.validation("Task \(task.label) belongs to the topic \"\(name)\" of the Research Plan, and \(found). Use that topic; where the name fits none or several, tell the researcher and stop")
        }
    }

    /// The newest published result of this question.
    private static func newestResult(of task: ScreeningTask, in updates: [ResearchUpdate]) -> ResearchUpdate? {
        updates.last { $0.screening.map { $0.task.lowercased() == task.label.lowercased() && $0.question == task.question } ?? false }
    }

    /// The tasks the plan gives this topic, each with the state of its newest result.
    static func tasks(of shown: ResearchTopicShow, plan: String, topics: [ResearchTopicSummary]) -> [ResearchScreeningTask]? {
        let tasks = ScreeningTask.all(inPlan: plan).filter { $0.named(among: topics.map { ($0.id, $0.title) }) == [shown.topic.id] }.map { task -> ResearchScreeningTask in
            let newest = newestResult(of: task, in: shown.updates)
            let data = shown.screenings?.first { $0.updateID == newest?.id }?.state
            let state = newest == nil ? "notScreened" : newest?.screening?.rule != task.rule ? "ruleChanged" : data ?? "current"
            return ResearchScreeningTask(
                label: task.label, question: task.question, rule: task.rule, state: state, updateID: newest?.id,
                usedRule: task.rule == nil ? nil : newest?.screening?.rounds.last.map { task.isRule($0.conditions) },
                next: state == "current" ? "Work with the matches of update \(newest?.id ?? ""). Do not choose Samples yourself."
                    : "First run topics screen --topic \(shown.topic.id) --task \(task.label)\(task.rule == nil ? " --where '<conditions>'" : ""), look at the result, then give --approve \(task.label) to the topics submit of the analysis. Do not choose Samples yourself."
            )
        }
        return tasks.isEmpty ? nil : tasks
    }

    private static func answer(_ data: Data, exitCode: Int32, output: URL?) throws -> (output: String?, exitCode: Int32) {
        guard let output else { return (String(decoding: data, as: UTF8.self), exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, exitCode)
    }
}
