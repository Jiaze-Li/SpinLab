import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// `topics submit --tool-result <id> --topic <id>`: a result goes into a topic without anybody restating the topic's conclusions.
/// Synthetic loops as in `AnalysisToolPublicationTests`; the run up to the web page is in `scripts/research_e2e.py`.
@Suite("Research topics: a tool result alone", .rulesGlobalState)
struct ResearchAddResultsTests {
    typealias Lab = AnalysisToolPublicationTests.Lab

    func submit(_ lab: Lab, _ words: [String]) throws -> ResearchSubmitResult {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.lease = lab.world.lease
        environment.toolResultsFolder = lab.tools.folder
        environment.topicSaveRequestsDirectory = lab.world.scratch.appending(path: "requests", directoryHint: .isDirectory)
        environment.topicSaveWaitTimeout = 0.2
        environment.progress = { _ in }
        environment.researchPublishDirectory = lab.world.scratch.appending(path: "publish", directoryHint: .isDirectory)
        return try ResearchTopicSubmitTests.decode(InboxAgentCommandLine.run(
            command: "topics", arguments: ["SpinLab", "--inbox-agent", "topics", "submit"] + words + ["--library", lab.world.e.root.path], environment: environment
        ))
    }

    @Test("A result that cannot be judged is added to a topic; its conclusions and open points stay, and again adds nothing")
    func added() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let points = try [1, 1.4, 0.8].enumerated().map { try lab.measure($0 * 30, factor: $1, salt: $0) }
        var draft = lab.world.draft([])
        draft.claims[0].state = .uncertain
        draft.claims[0].limits = ["one look"]
        draft.synthesis = .init(uncertain: [.init(updateID: nil, claimID: "c1")], next: ["Measure 90°."])
        let first = try lab.world.save(draft)
        let topicID = try #require(first.topicID, "\(first.problems)")
        lab.world.lease.release()
        let report = try lab.run(points)
        #expect(report.state == .cannotJudge, "\(report.summary)")

        let before = try #require(try lab.world.service.show(topicID: topicID))
        let result = try submit(lab, ["--topic", topicID, "--tool-result", report.id])
        #expect(result.state == "localOnly" && result.save?.state == "saved" && result.topicID == topicID, "\(result)")
        let after = try #require(try lab.world.service.show(topicID: topicID))
        let update = try #require(after.updates.last)
        #expect(after.updates.count == 2 && update.id == result.updateID && update.previousUpdateID == first.updateID)
        #expect(update.onlyAddsResults && update.claims.isEmpty && update.author.kind == "spinlab")
        #expect(update.synthesis == before.updates.last?.synthesis, "the topic's judgement stays as it was")
        let kept = try #require(update.toolResults?.first)
        #expect(kept.id == report.id && kept.state == "cannotJudge" && kept.summary == report.summary && kept.points.map(\.dataset.id) == points.compactMap(\.source))
        #expect(update.title.contains("R_AHE(3ω)") && update.title.contains("30 K") && !update.title.contains("判断不了"), "\(update.title)")
        #expect(update.samples.map(\.uid) == [lab.world.e.s.uidA])
        // The short form an agent continues from names it as a result without a judgement.
        #expect(ResearchTopicBrief(after).updates.map(\.addsResults) == [nil, [report.id]])

        let again = try submit(lab, ["--topic", topicID, "--tool-result", report.id])
        #expect(again.save?.state == "alreadyStored" && again.updateID == update.id)
        // Of two, only the one that is not there yet is added.
        let other = try lab.run(Array(points.prefix(2)))
        let both = try submit(lab, ["--topic", topicID, "--tool-result", "\(report.id),\(other.id)"])
        let all = try #require(try lab.world.service.show(topicID: topicID))
        #expect(both.save?.state == "saved" && all.updates.map { $0.toolResults?.map(\.id) ?? [] } == [[], [report.id], [other.id]])

        // A judgement after it continues from the same conclusions.
        #expect(lab.world.lease.acquire(rootURL: lab.world.e.root) == .writable)
        var next = lab.world.draft([], topic: topicID)
        next.claims[0].state = .uncertain
        next.claims[0].limits = ["three angles"]
        next.claims[0].evidence = [report.id]
        next.toolResults = [report.id]
        next.synthesis = all.updates.last?.synthesis ?? .init()
        next.synthesis.uncertain.append(.init(updateID: nil, claimID: "c1"))
        let judged = try lab.world.save(next, filling: ThreeOmegaResearchEvidence.Filling(toolResultsFolder: lab.tools.folder))
        #expect(judged.state == "saved", "\(judged.problems)")
    }

    @Test("What SpinLab cannot check is refused with a way on, and nothing is written")
    func refused() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let points = try [1, 1.4, 0.8].enumerated().map { try lab.measure($0 * 30, factor: $1, salt: $0) }
        let report = try lab.run(points)
        var wrong = points
        wrong[1].value *= 1.1
        let changed = try lab.run(wrong)
        let first = try lab.world.save(lab.world.draft([try lab.world.pick(#require(points[0].source))]))
        let topicID = try #require(first.topicID, "\(first.problems)")
        lab.world.lease.release()
        let before = try ThreeOmegaReadOnlyAnalysisTests().snapshot(lab.world.e.root)
        func expectRefused(_ id: String, topic: String, saying text: String) throws {
            let save = try #require(try submit(lab, ["--topic", topic, "--tool-result", id]).save)
            #expect(save.state == "refused" && save.problems.contains { $0.contains(text) }, "\(text): \(save.problems)")
        }
        // A result calculated on another Mac: the id alone is known here, and the answer says how to get it.
        try expectRefused("sym-00000000", topic: topicID, saying: "--sample")
        try expectRefused(changed.id, topic: topicID, saying: "its values are not the R_AHE")
        try expectRefused(report.id, topic: "top_20270101_00000000", saying: "does not exist")
        for words in [["--tool-result", report.id], ["--topic", topicID, "--tool-result", report.id, "--approve", "A"], ["--topic", topicID, "--tool-result", report.id, "--draft", "x.json"]] {
            #expect(throws: AppError.self, "\(words)") { try submit(lab, words) }
        }
        // A draft without a claim is not the way to do it: its author would be the agent.
        var bare = lab.world.draft([], topic: topicID)
        bare.claims = []
        bare.synthesis = .init()
        bare.toolResults = [report.id]
        let file = lab.world.scratch.appending(path: "bare.json")
        try ResearchTopicStore.makeEncoder().encode(bare).write(to: file)
        #expect(throws: AppError.self) { try submit(lab, ["--draft", file.path]) }
        #expect(try ThreeOmegaReadOnlyAnalysisTests().snapshot(lab.world.e.root) == before)
    }
}
