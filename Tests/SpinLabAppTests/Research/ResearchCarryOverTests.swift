import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// `topics draft` and the mark of what a new update took over from the last one (#1142).
@Suite("Research topics: what is carried over")
struct ResearchCarryOverTests {
    typealias C = ResearchCarryOver
    static let m01 = "M01 [measure, proposed] PN999, 0° and 60°, 70 K. Why: one sweep. Remaining: the repeat. Changes the judgment if: it moves."
    static let m02 = "M02 [measure, approved] PN999, 90 K. Why: no reference. Remaining: all. Changes the judgment if: another sign."

    private func ref(_ update: String?, _ claim: String, _ note: String? = nil) -> ResearchClaimRef { .init(updateID: update, claimID: claim, note: note) }

    private var before: ResearchSynthesis {
        .init(known: [ref("u1", "c1"), ref("u1", "c2")], uncertain: [ref("u1", "c3")],
              conflicts: [.init(text: "Old and new disagree.", claims: [ref("u1", "c1"), ref("u1", "c3")])],
              next: [Self.m01, Self.m02, "M03 [measure, done] PN1. Why: x. Closed: measured.", "Check the current."])
    }

    private func claim(_ id: String, against: [ResearchClaimRef] = []) -> ResearchClaim {
        .init(id: id, text: "x", state: .uncertain, change: against.isEmpty ? .new : .supports, against: against, limits: ["x"])
    }

    @Test("A draft starts with every item of the last update, each marked; a closed experiment is not taken over")
    func start() {
        let start = C.carried(before)
        #expect(start.known.map(\.claimID) == ["c1", "c2"] && (start.known + start.uncertain).allSatisfy { $0.note == "沿用上次，未复查" })
        #expect(start.conflicts.map(\.text) == ["Old and new disagree.（沿用上次，未复查）"])
        #expect(start.next == [Self.m01, Self.m02, "Check the current."].map { "\($0)（沿用上次，未复查）" })
        #expect(C.markedItems(start) == ["known u1/c1", "known u1/c2", "uncertain u1/c3", "conflict: Old and new disagree.", "M01", "M02", "Check the current."])
        // The mark of a mark is one mark.
        #expect(C.carried(start) == start && C.unmarked(start).next == [Self.m01, Self.m02, "Check the current."])
    }

    @Test("SpinLab sets the mark on everything copied, whoever left it out; a claim against it, a change or a stated check lifts it")
    func marking() {
        var draft = C.unmarked(C.carried(before))   // the marks taken off, and nothing said
        #expect(C.marking(draft, claims: [claim("c1")], before: before, own: "u2") == C.carried(before))

        draft.known = [ref("u1", "c1", "已复查：recompute of u1, unchanged"), ref("u1", "c2", "已复查：  "), ref(nil, "c1"), ref("u2", "c1")]
        draft.conflicts[0].text += "（已复查：both sweeps read again）"
        draft.next = [Self.m01.replacingOccurrences(of: "proposed", with: "partly done"), Self.m02, "G01 [grow, proposed] a second film. Why: x. Remaining: x. Changes the judgment if: x."]
        let stored = C.marking(draft, claims: [claim("c1", against: [ref("u1", "c3")])], before: before, own: "u2")
        #expect(stored.known.map(\.note) == ["已复查：recompute of u1, unchanged", C.mark, nil, nil], "an empty check is none, and a claim of this update needs none")
        #expect(stored.uncertain.map(\.note) == [nil], "this update has a claim against it")
        #expect(stored.conflicts[0].text == "Old and new disagree.（已复查：both sweeps read again）")
        #expect(stored.next == [draft.next[0], "\(Self.m02)（\(C.mark)）", draft.next[2]])
        #expect(C.markedItems(stored) == ["known u1/c2", "M02"])

        // What was checked in one round is not checked in the next one: copied with its words, it gets the mark again.
        let later = C.marking(stored, claims: [], before: stored, own: "u3")
        #expect(later.known.map(\.note) == [C.mark, C.mark, nil, C.mark])
        #expect(later.conflicts[0].text == "Old and new disagree.（\(C.mark)）" && later.next.allSatisfy { $0.hasSuffix("（\(C.mark)）") })
        // A first update has nothing to take over.
        #expect(C.marking(.init(known: [ref("u1", "c1")], next: ["x"]), claims: [], before: nil, own: "u1") == .init(known: [ref("u1", "c1")], next: ["x"]))
    }

    @Test("What the last update held and this one does not name is reported")
    func leftOut() {
        let now = ResearchSynthesis(known: [ref("u1", "c1")], next: [Self.m02])
        #expect(C.leftOut(now, claims: [claim("c1", against: [ref("u1", "c3")])], before: before) == ["known u1/c2", "\(Self.m01.prefix(90))…"])
        #expect(C.leftOut(C.carried(before), claims: [], before: before).isEmpty && C.leftOut(now, claims: [], before: nil).isEmpty)
    }

    @Test("topics draft writes a new file that submit accepts once it is filled; the same draft saved again is the stored update")
    func draftCommand() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        var first = f.week1()
        first.synthesis.next = [Self.m01, Self.m02]
        let saved = try f.service().save(draft: first, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        let (topicID, u1) = (try #require(saved.topicID, "\(saved.problems)"), try #require(saved.updateID))
        #expect(saved.carriedOver == [] && saved.leftOut == [])
        #expect(try ResearchPlanStore(rootURL: f.root).append("# Plan", basedOn: 0, lease: f.lease) == .saved)
        let file = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_start_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let before = try f.snapshot()
        func run(_ words: [String]) throws -> String {
            var environment = InboxAgentCommandLine.Environment()
            environment.configureRules = { "seeded" }
            environment.isolation = nil
            environment.lease = f.lease
            let out = try InboxAgentCommandLine.run(
                command: "topics", arguments: ["SpinLab", "--inbox-agent", "topics", "draft"] + words + ["--library", f.root.path], environment: environment
            )
            return try #require(out.output)
        }
        let started = try JSONDecoder().decode(ResearchDraftCommand.Started.self, from: Data(run(["--topic", topicID, "--out", file.path]).utf8))
        #expect(started.baseline == u1 && started.planRevision == 1 && started.baselinePlanRevision == nil && started.carriedOver == ["known \(u1)/c1", "M01", "M02"])
        #expect(throws: (any Error).self, "a draft is never replaced") { try run(["--topic", topicID, "--out", file.path]) }
        #expect(throws: (any Error).self) { try run(["--topic", "top_nope"]) }
        #expect(throws: (any Error).self) { try run([]) }
        #expect(try f.snapshot() == before)
        var draft = try InboxAgentCommandLine.readDraft(file.path)
        let printed = try JSONDecoder().decode(ResearchDraft.self, from: Data(run(["--topic", topicID]).utf8))
        #expect(printed == draft && draft.topic.id == topicID && draft.planRevision == 1)

        let empty = try f.service().save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(empty.state == "refused" && empty.problems.contains { $0.contains("title is empty") }, "an unfilled start is no update")
        (draft.title, draft.summary, draft.author.name) = ("Week 2", "Nothing new was measured.", "test-agent")
        draft.claims = [.init(id: "c1", text: "Still open.", state: .uncertain, change: .new, limits: ["nothing measured"])]
        draft.synthesis.uncertain = [.init(updateID: nil, claimID: "c1")]
        draft.synthesis.next.removeLast()
        let second = try f.service().save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(second.state == "saved" && second.carriedOver == ["known \(u1)/c1", "M01"] && second.leftOut?.count == 1 && second.leftOut?[0].hasPrefix("M02") == true, "\(second)")
        let stored = try #require(try f.service().show(topicID: topicID)?.updates.last)
        #expect(stored.synthesis.known == [.init(updateID: u1, claimID: "c1", note: C.mark)] && stored.synthesis.next == ["\(Self.m01)（\(C.mark)）"])
        // Again, with the marks and without them: the same update, although it is the latest one of the topic now.
        for synthesis in [draft.synthesis, C.unmarked(draft.synthesis)] {
            var again = draft
            again.synthesis = synthesis
            let repeated = try f.service().save(draft: again, figuresFolder: nil, filling: ResearchEvidenceStandIn())
            #expect(repeated.state == "alreadyStored" && repeated.updateID == second.updateID, "\(repeated)")
        }
    }
}
