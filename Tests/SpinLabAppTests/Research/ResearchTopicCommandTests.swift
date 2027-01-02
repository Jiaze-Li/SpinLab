import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// #666: `--inbox-agent topics list | show | save` reads its words strictly and reports like the other commands.
@Suite("Research topics: command line")
struct ResearchTopicCommandTests {
    private func run(
        _ words: [String],
        library: URL,
        lease: LibraryWriteLease,
        requestsDirectory: URL? = nil,
        timeout: TimeInterval = 0.25
    ) throws -> (output: String?, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.lease = lease
        environment.topicSaveRequestsDirectory = requestsDirectory ?? library.deletingLastPathComponent().appending(path: "requests-\(UUID().uuidString)")
        environment.topicSaveWaitTimeout = timeout
        return try InboxAgentCommandLine.run(
            command: "topics", arguments: ["SpinLab", "--inbox-agent", "topics"] + words + ["--library", library.path], environment: environment
        )
    }

    @Test("A report pins the version read by the agent, even after a newer edit")
    func researchPlanRevision() throws {
        let f = try ResearchTopicFixture.make(samples: 10)
        defer { f.cleanup() }
        let store = ResearchPlanStore(rootURL: f.root)
        let first = try store.append("# Direction\nCompare matched loops.", basedOn: 0, lease: f.lease)
        #expect(first == .saved)
        let before = try f.snapshot()
        let result = try run(["plan"], library: f.root, lease: f.lease)
        let output = try #require(result.output)
        let plan = try JSONDecoder().decode(ResearchPlanStore.Snapshot.self, from: Data(output.utf8))
        #expect(plan.revision == 1)
        #expect(plan.markdown == "# Direction\nCompare matched loops.")
        // A reading command names the Library, for the writing one that follows.
        for words in [["plan"], ["list"]] {
            let text = try #require(try run(words, library: f.root, lease: f.lease).output)
            let answer = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            #expect(answer["library"] as? String == f.root.path, "\(words)")
        }
        #expect(try f.snapshot() == before)

        var draft = f.week1()
        draft.planRevision = plan.revision
        _ = try store.append("# Second", basedOn: 1, lease: f.lease)
        let saved = try f.service().save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        let id = try #require(saved.topicID)
        let topic = try f.service().show(topicID: id)
        let shown = try #require(topic)
        #expect(shown.updates.first?.planRevision == 1)
        #expect(try store.read().revision == 2)
        // The same text made for another version of the plan is another update, not the stored one.
        draft.topic = .init(id: id, title: nil, question: nil)
        draft.planRevision = 2
        let again = try f.service().save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(again.state == "saved", "\(again.problems)")
        draft.planRevision = 3
        let refused = try f.service().save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(refused.state == "refused")
    }

    @Test("save, list and show print Contract v1 JSON; saving again reports the stored update; strict words are refused")
    func saveListShow() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let draftURL = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_draft_\(UUID().uuidString).json")
        let figures = try f.figureFolder(sampleUID: f.uids[0], datasetID: f.datasetIDs[0])
        defer { try? FileManager.default.removeItem(at: draftURL); try? FileManager.default.removeItem(at: figures) }
        try ResearchTopicStore.makeEncoder().encode(f.week1()).write(to: draftURL)

        let saved = try run(["save", "--draft", draftURL.path, "--figures", figures.path], library: f.root, lease: f.lease)
        #expect(saved.exitCode == 0)
        let result = try JSONDecoder().decode(ResearchSaveResult.self, from: Data(try #require(saved.output).utf8))
        #expect(result.schema == "spinlab.research-save/v1" && result.state == "saved" && result.topicCreated)
        #expect(result.writer == "command")
        #expect(result.written.contains { $0.hasSuffix("/update.json") } && result.written.contains { $0.hasSuffix("/figures/fig_1.png") })

        let again = try run(["save", "--draft", draftURL.path, "--figures", figures.path], library: f.root, lease: f.lease)
        let stored = try JSONDecoder().decode(ResearchSaveResult.self, from: Data(try #require(again.output).utf8))
        #expect(again.exitCode == 0 && stored.state == "alreadyStored" && stored.updateID == result.updateID)

        let listed = try run(["list"], library: f.root, lease: f.lease)
        let list = try JSONDecoder().decode(ResearchTopicList.self, from: Data(try #require(listed.output).utf8))
        #expect(list.topics.map(\.id) == [result.topicID])
        // What is printed is where the topic stands; the whole topic goes to a file.
        let whole = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_show_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: whole) }
        let (topicID, updateID) = (try #require(result.topicID), try #require(result.updateID))
        let shown = try run(["show", "--topic", topicID, "--out", whole.path], library: f.root, lease: f.lease)
        let show = try JSONDecoder().decode(ResearchTopicShow.self, from: Data(contentsOf: whole))
        #expect(show.updates.map(\.id) == [result.updateID] && show.datasets.allSatisfy { $0.state == "current" })
        let brief = try JSONDecoder().decode(ResearchTopicBrief.self, from: Data(try #require(shown.output).utf8))
        let week1 = f.week1()
        #expect(brief.updates.map(\.id) == [updateID] && brief.datasetsChanged.isEmpty && brief.datasetsCurrent > 0 && brief.library == f.root.path)
        #expect(brief.standing.known.map(\.ref) == ["\(updateID)/c1"] && brief.standing.known.first?.text == week1.claims.first { $0.id == "c1" }?.text)
        #expect(brief.standing.next == week1.synthesis.next && shown.output?.contains("fig_1") == false)
        let one = try run(["show", "--topic", topicID, "--update", updateID], library: f.root, lease: f.lease)
        let update = try JSONDecoder().decode(ResearchUpdateBrief.self, from: Data(try #require(one.output).utf8))
        #expect(update.update.claims == show.updates[0].claims && update.update.evidence.map(\.value) == show.updates[0].evidence.map(\.value))
        #expect(update.figures == show.updates[0].figures.count && update.update.figures.isEmpty && !show.updates[0].figures.isEmpty)
        #expect(throws: AppError.self) { _ = try run(["show", "--topic", topicID, "--update", "upd_nope"], library: f.root, lease: f.lease) }

        // Strict words: nothing is guessed or ignored.
        #expect(throws: AppError.self) { _ = try run(["save"], library: f.root, lease: f.lease) }
        #expect(throws: AppError.self) { _ = try run(["save", "--draft", draftURL.path, "--bogus", "x"], library: f.root, lease: f.lease) }
        #expect(throws: AppError.self) { _ = try run(["save", "--draft", draftURL.path, "--draft", draftURL.path], library: f.root, lease: f.lease) }
        #expect(throws: AppError.self) { _ = try run(["show"], library: f.root, lease: f.lease) }
        #expect(throws: AppError.self) { _ = try run(["show", "--topic", "top_nope"], library: f.root, lease: f.lease) }
        #expect(throws: AppError.self) { _ = try run(["delete"], library: f.root, lease: f.lease) }
        #expect(throws: AppError.self) { _ = try run(["list", "--out", f.root.appending(path: "x.json").path], library: f.root, lease: f.lease) }
    }

    @Test("A refused draft exits 3 and an unanswered open-Library handoff exits 3 as noAnswer, both with nothing written")
    func refusedExitCodes() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let draftURL = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_draft_\(UUID().uuidString).json")
        let requestsDir = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_reqs_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: draftURL); try? FileManager.default.removeItem(at: requestsDir) }
        var bad = f.week1(); bad.evidence[0].datasets[0].revision = 7
        try ResearchTopicStore.makeEncoder().encode(bad).write(to: draftURL)
        let before = try f.snapshot()
        let refused = try run(["save", "--draft", draftURL.path], library: f.root, lease: f.lease, requestsDirectory: requestsDir)
        #expect(refused.exitCode == 3 && refused.output?.contains("\"state\" : \"refused\"") == true)

        try ResearchTopicStore.makeEncoder().encode(f.week1()).write(to: draftURL)
        f.lease.release()
        let holder = LibraryWriteLease(lockDirectory: f.leaseDirectory)
        #expect(holder.acquire(rootURL: f.root) == .writable)
        let other = LibraryWriteLease(lockDirectory: f.leaseDirectory)
        let noAnswer = try run(["save", "--draft", draftURL.path], library: f.root, lease: other, requestsDirectory: requestsDir, timeout: 0.2)
        #expect(noAnswer.exitCode == 3 && noAnswer.output?.contains("\"state\" : \"noAnswer\"") == true)
        holder.release()
        #expect(try f.snapshot() == before)
    }
}
