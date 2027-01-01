import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// `topics screen` and `topics screen-approve` (#1115): a task of the Research Plan, the rounds an agent is shown, and the
/// result SpinLab publishes. Synthetic data only, as in `ScreeningRunTests`.
@Suite("Screening task of a topic", .rulesGlobalState)
struct ScreeningTaskTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests
    static let asked = "一阶近似相同，二阶或三阶随角度变"

    struct World {
        let w: ResearchTopicSubmitTests.World
        let topicID: String
        var root: URL { w.e.root }
        var service: ResearchTopicService { ResearchTopicService(rootURL: w.e.root, assets: w.e.service, lease: w.lease) }

        /// 0° and 30° with the same 1ω and half the 3ω at 30°, a topic with one claim, and a plan with the task.
        static func make() throws -> World {
            let w = try ResearchTopicSubmitTests.World.make()
            _ = try T().add(w.e, device: "60deg", csv: ScreeningRunTests.thirdScaled(T.csv(salt: 7), by: 0.5))
            #expect(w.lease.acquire(rootURL: w.e.root) == .writable)
            defer { w.lease.release() }
            let service = ResearchTopicService(rootURL: w.e.root, assets: w.e.service, lease: w.lease)
            let saved = try service.save(draft: w.draft(withEvidence: false), figuresFolder: nil, filling: ThreeOmegaResearchEvidence.Filling())
            #expect(try ResearchPlanStore(rootURL: w.e.root).append("# Plan\n\n- 筛选 A：\(ScreeningTaskTests.asked)\n", basedOn: 0, lease: w.lease) == .saved)
            return World(w: w, topicID: try #require(saved.topicID, "\(saved.problems)"))
        }

        func run(_ words: [String]) throws -> (output: String?, exitCode: Int32) {
            var environment = InboxAgentCommandLine.Environment()
            environment.configureRules = { "seeded" }
            environment.isolation = nil
            environment.lease = w.lease
            environment.topicSaveRequestsDirectory = w.scratch.appending(path: "requests", directoryHint: .isDirectory)
            environment.topicSaveWaitTimeout = 0.2
            environment.researchPublishDirectory = w.scratch.appending(path: "publish", directoryHint: .isDirectory)
            environment.screeningFolder = w.scratch.appending(path: "screenings", directoryHint: .isDirectory)
            return try InboxAgentCommandLine.run(command: "topics", arguments: ["SpinLab", "--inbox-agent", "topics"] + words + ["--library", root.path], environment: environment)
        }

        func screen(_ conditions: String, reason: String? = nil, task: String = "A") throws -> ResearchScreenRound {
            let out = try run(["screen", "--topic", topicID, "--task", task, "--where", conditions] + (reason.map { ["--reason", $0] } ?? []))
            return try JSONDecoder().decode(ResearchScreenRound.self, from: Data(try #require(out.output).utf8))
        }

        func approve() throws -> ResearchSubmitResult {
            try ResearchTopicSubmitTests.decode(run(["screen-approve", "--topic", topicID, "--task", "a"]))
        }

        func show() throws -> ResearchTopicShow { try #require(try service.show(topicID: topicID)) }
    }

    @Test("An agent changes the conditions with a reason, approves by the task's name, and SpinLab stores the result it showed last")
    func screenAndApprove() throws {
        let w = try World.make(); defer { w.w.cleanup() }
        #expect(throws: (any Error).self, "nothing was shown yet") { try w.approve() }
        let first = try w.screen("flat(1w) and varies(3w, 80%)")
        #expect(first.question == Self.asked && first.round == 1 && first.result.matches.isEmpty && first.result.run == nil && first.result.page == nil)
        #expect(throws: (any Error).self, "a second round needs its reason") { try w.screen("flat(1w) and varies(3w)") }
        let second = try w.screen("flat(1w) and varies(3w)", reason: "80% is more than any device shows")
        #expect(second.round == 2 && second.result.matches.map(\.sampleUID) == [w.w.e.s.uidA])

        let before = try w.show()
        let approved = try w.approve()
        #expect(approved.state == "localOnly" && approved.save?.state == "saved" && approved.analysis == "done", "\(approved)")
        let after = try w.show()
        let update = try #require(after.updates.last)
        let screening = try #require(update.screening)
        #expect(after.updates.count == before.updates.count + 1 && update.claims.isEmpty && update.planRevision == 1)
        #expect(update.synthesis == before.updates.last?.synthesis, "the topic's judgement stays as it was")
        #expect(screening.task == "A" && screening.question == Self.asked)
        #expect(screening.rounds.map(\.conditions) == ["flat(1w) and varies(3w, 80%)", "flat(1w) and varies(3w)"])
        #expect(screening.rounds.map(\.reason) == [nil, "80% is more than any device shows"])
        let match = try #require(screening.matches.first?.measurements.first)
        #expect(screening.matches.count == 1 && match.columns == ["R_AHE 1ω (Ω)", "R_AHE 2ω (Ω)", "R_AHE 3ω (Ω)"] && match.rows.map(\.angle) == ["0°", "30°", "60°"])
        #expect(!match.figures.isEmpty && Set(match.figures).isSubset(of: Set(update.figures.map(\.id))) && update.figures.allSatisfy { $0.origin != nil })
        #expect(try w.service.figureProblems(of: [update]).isEmpty)
        #expect(!screening.notes.contains { $0.contains("could not draw") })
        // Every figure stands at the match whose Sample and sweeps it shows; a match without one says so.
        let report = try ScreeningRun.run(question: "flat(1w) and varies(3w)", sampleUIDs: [], rootURL: w.root, service: w.w.e.service)
        let rounds = ScreeningTaskRounds(topicID: w.topicID, task: .init(label: "A", question: Self.asked))
        let foreign = update.figures.map { figure in var other = figure; other.sampleUID = w.w.e.s.uidB; return other }
        for figures in [[], foreign] {
            let bare = rounds.published(report, figures: figures, measured: [])
            #expect(bare.matches.first?.measurements.first?.figures == [] && bare.notes.contains { $0.contains("could not draw a figure") })
        }
        #expect(after.screenings == [.init(updateID: update.id, state: "current", added: 0, revised: 0, gone: 0)])

        // The same approval again stores nothing twice.
        #expect(try w.approve().updateID == update.id)
        #expect(try w.show().updates.count == after.updates.count)

        // New data: the stored result says so, and a result shown before the data changed cannot be approved.
        let usable = try w.screen("higheronly(2w, 3w)")
        #expect(usable.round == 1, "a new list after publishing")
        #expect(usable.result.matches.first?.caveats == ["one temperature only"], "\(usable.result.matches)")
        let weighed = try ScreeningRun.run(question: "higheronly(2w, 3w)", sampleUIDs: [], rootURL: w.root, service: w.w.e.service)
        #expect(rounds.published(weighed, figures: [], measured: []).matches.first?.caveats == ["one temperature only"])
        _ = try T().add(w.w.e, device: "90deg", csv: T.csv(salt: 9))
        #expect(throws: (any Error).self) { try w.approve() }
        let later = try w.show()
        #expect(later.updates.count == after.updates.count && later.screenings?.first?.state == "changed" && later.screenings?.first?.added == 1)
        let status = ResearchTopicPublisher.status(from: later.datasets, screenings: later.screenings, checkedAt: "now")
        #expect(status.screenings?[update.id]?.state == "changed")
    }

    @Test("The researcher's rule in the plan is what an agent uses for the topic; other conditions need a reason and show as such")
    func ruleOfTheTopic() throws {
        let w = try World.make(); defer { w.w.cleanup() }
        func plan(_ line: String, after revision: Int) throws {
            #expect(w.w.lease.acquire(rootURL: w.root) == .writable)
            defer { w.w.lease.release() }
            #expect(try ResearchPlanStore(rootURL: w.root).append(line, basedOn: revision, lease: w.w.lease) == .saved)
        }
        func tasks() throws -> [ResearchScreeningTask]? {
            let out = try w.run(["show", "--topic", w.topicID])
            return try JSONDecoder().decode(ResearchTopicShow.self, from: Data(try #require(out.output).utf8)).screeningTasks
        }
        func screen(_ words: [String] = []) throws -> ResearchScreenRound {
            let out = try w.run(["screen", "--topic", w.topicID, "--task", "A"] + words)
            return try JSONDecoder().decode(ResearchScreenRound.self, from: Data(try #require(out.output).utf8))
        }
        #expect(try tasks() == nil, "a task that names no topic is given to none")
        #expect(throws: (any Error).self, "no rule and no conditions") { try screen() }

        try plan("- 筛选 A（submit example）：\(Self.asked)。规则：higheronly（2w，3w）", after: 1)
        let open = try #require(try tasks()?.first)
        #expect(open.rule == "higheronly(2w,3w)" && open.question == Self.asked && open.state == "notScreened" && open.next.contains("topics screen --topic \(w.topicID) --task A,"))
        let first = try screen()
        #expect(first.rule == "higheronly(2w,3w)" && first.result.matches.map(\.sampleUID) == [w.w.e.s.uidA])
        #expect(throws: (any Error).self, "not the rule, and no reason") { try screen(["--where", "varies(3w)"]) }
        let approved = try w.approve()
        let stored = try #require(try w.show().updates.last?.screening)
        #expect(stored.rule == "higheronly(2w,3w)" && stored.rounds.map(\.reason) == [nil])
        let done = try #require(try tasks()?.first)
        #expect(done.state == "current" && done.updateID == approved.updateID && done.usedRule == true)

        // Other conditions stay possible, say why, and do not change the rule.
        #expect(try screen(["--where", "varies(3w)", "--reason", "the 1ω file is missing"]).rule == "higheronly(2w,3w)")
        _ = try w.approve()
        let other = try #require(try w.show().updates.last?.screening)
        #expect(other.rule == "higheronly(2w,3w)" && other.rounds.map(\.conditions) == ["varies(3w)"] && other.rounds.map(\.reason) == ["the 1ω file is missing"])
        #expect(try tasks()?.first?.usedRule == false)

        // The researcher changes the rule, names another topic, or writes one that cannot be read.
        try plan("筛选 A（Submit example）：\(Self.asked)。规则：varies(3w, 20%)", after: 2)
        #expect(try tasks()?.first?.state == "ruleChanged")
        #expect(try screen().result.matches.count == 1)
        try plan("筛选 A（another topic）：\(Self.asked)。规则：varies(3w)", after: 3)
        #expect(throws: (any Error).self) { try screen() }
        #expect(try tasks() == nil)
        try plan("筛选 A（Submit example）：\(Self.asked)。规则：差不多就行", after: 4)
        #expect(throws: (any Error).self) { try screen() }
        #expect(throws: (any Error).self, "no way around a rule that cannot be read") { try screen(["--where", "varies(3w)", "--reason", "the rule is unclear"]) }

        // A damaged plan does not hide the topic.
        let folder = w.root.appending(path: "records/research-plan", directoryHint: .isDirectory)
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.lastPathComponent.hasPrefix("5-") {
            try Data("edited".utf8).write(to: file)
        }
        let shown = try JSONDecoder().decode(ResearchTopicShow.self, from: Data(try #require(w.run(["show", "--topic", w.topicID]).output).utf8))
        #expect(shown.updates.count == 3 && shown.screeningTasks == nil && shown.screeningTasksUnread != nil)
    }

    @Test("Only the plan defines a task, and no draft file can hold a screening result")
    func taskAndDraft() throws {
        let w = try World.make(); defer { w.w.cleanup() }
        #expect(throws: (any Error).self) { try w.screen("flat(1w)", task: "B") }
        #expect(throws: (any Error).self) { try w.run(["screen", "--topic", w.topicID, "--task", "A", "--where", "flat(1w)", "--question", "another"]) }
        #expect(throws: (any Error).self) { try w.run(["screen-approve", "--topic", w.topicID, "--task", "A", "--sample", w.w.e.s.uidA]) }
        var draft = w.w.draft(withEvidence: false)
        draft.screening = ResearchScreening(task: "A", question: Self.asked, conditions: [], comparedWithin: "", rounds: [], matches: [], cannotJudge: [], nonMatches: 0, notes: [], measured: [])
        let file = try w.w.write(draft)
        #expect(throws: (any Error).self) { try w.run(["save", "--draft", file.path]) }
        #expect(try w.show().updates.count == 1)

        let plan = "# 研究计划\n筛选 A：问题一\n- **Screening B:** question two\n> 任务b2: 三\n我们筛选样品：不是任务\n筛选 a: 重复"
        #expect(ScreeningTask.all(inPlan: plan).map(\.label) == ["A", "B", "b2", "a"])
        #expect(ScreeningTask.all(inPlan: plan).map(\.question) == ["问题一", "question two", "三", "重复"])
        let full = "**筛选 A（SRO 非线性输运）：** 一阶近似相同。规则：`flat(1w, 10%) and varies(3w)`\nScreening B (top_1): what varies? Rule: varies(2w)\n筛选 C：规则不明的样品"
        #expect(ScreeningTask.all(inPlan: full) == [
            .init(label: "A", question: "一阶近似相同", topic: "SRO 非线性输运", rule: "flat(1w, 10%) and varies(3w)"),
            .init(label: "B", question: "what varies?", topic: "top_1", rule: "varies(2w)"), .init(label: "C", question: "规则不明的样品")
        ])
        let named = ScreeningTask(label: "A", question: "", topic: "SRO 非线性输运")
        #expect(named.named(among: [("1", "SRO非线性输运"), ("2", "SRO 非线性输运 (111)")]) == ["1"])
        #expect(named.named(among: [("2", "SRO 非线性输运 (111)"), ("3", "STO")]) == ["2"])
        #expect(throws: (any Error).self, "two tasks with one label") { try ScreeningTask.named("A", inPlan: plan) }
    }
}
