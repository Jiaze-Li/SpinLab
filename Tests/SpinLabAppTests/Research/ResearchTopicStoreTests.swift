import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// #666 part A: Research Topics and their immutable updates in a V2 Library. Synthetic data, temporary folders only.
@Suite("Research topics: store, validation, safety")
struct ResearchTopicStoreTests {
    typealias T = AssetTestSupport

    private func saved(_ result: ResearchSaveResult, sourceLocation: SourceLocation = #_sourceLocation) throws -> (topic: String, update: String) {
        #expect(result.state == "saved", "\(result.problems)", sourceLocation: sourceLocation)
        return (try #require(result.topicID, sourceLocation: sourceLocation), try #require(result.updateID, sourceLocation: sourceLocation))
    }

    @Test("The two-week example saves, lists and reads back; earlier updates stay byte-identical; nothing else in the Library changes")
    func twoWeekExample() throws {
        let f = try ResearchTopicFixture.make(); defer { f.cleanup() }
        let service = f.service()
        let before = try f.snapshot(skippingResearch: true)

        let first = try saved(service.save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let afterWeek1 = try f.snapshot()
        let week2 = try saved(service.save(draft: f.week2(topicID: first.topic, firstUpdateID: first.update), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let second = try saved(service.save(draft: f.secondTopic(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        #expect(week2.topic == first.topic && second.topic != first.topic)

        // Immutable: every file of the first update is exactly as it was after week 1 (only topic.json lists one more).
        let now = try f.snapshot()
        for (path, data) in afterWeek1 where path.hasPrefix("records/research/\(first.topic)/updates/\(first.update)/") {
            #expect(now[path] == data, "\(path)")
        }
        // Existing records are untouched; two topics share a Sample without copying it.
        let after = try f.snapshot(skippingResearch: true)
        #expect(Set(after.keys).symmetricDifference(before.keys).isEmpty && after.filter { before[$0.key] != $0.value }.isEmpty,
                "changed: \(after.filter { before[$0.key] != $0.value }.keys) added/removed: \(Set(after.keys).symmetricDifference(before.keys))")

        let list = try service.list()
        #expect(list.topics.count == 2)
        let topic = try #require(list.topics.first { $0.id == first.topic })
        #expect(topic.updates.map(\.id) == [first.update, week2.update] && topic.latestUpdateID == week2.update)
        let shown = try #require(try service.show(topicID: first.topic))
        #expect(shown.updates.count == 2 && shown.updates[1].previousUpdateID == first.update && shown.updates[0].previousUpdateID == nil)
        let latest = shown.updates[1]
        #expect(latest.claims.first { $0.id == "c1" }?.against == [.init(updateID: first.update, claimID: "c1")])
        #expect(latest.synthesis.known.contains(.init(updateID: week2.update, claimID: "c1")), "this-update references are resolved to the stored ID")
        #expect(latest.claims.first { $0.id == "c2" }?.counterEvidence == ["e15"])
        #expect(latest.samples.count == 10 && latest.samples.allSatisfy { $0.name != nil && $0.batch != nil })
        #expect(shown.datasets.count == 20 && shown.datasets.allSatisfy { $0.state == "current" })
        let other = try #require(try service.show(topicID: second.topic))
        #expect(other.updates[0].evidence[0].datasets == shown.updates[0].evidence[0].datasets, "the same Dataset, referenced not copied")
    }

    @Test("The same content saved again returns the stored update and adds nothing")
    func sameContentOnce() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let service = f.service()
        let first = try saved(service.save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let files = try f.snapshot()
        let again = try service.save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(again.state == "alreadyStored" && again.topicID == first.topic && again.updateID == first.update && again.written.isEmpty)
        var next = f.week1(); next.topic = .init(id: first.topic, title: nil, question: nil)
        let toTopic = try service.save(draft: next, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(toTopic.state == "alreadyStored" && toTopic.updateID == first.update)
        #expect(try f.snapshot() == files)
    }

    @Test("A refused save says what is wrong and writes nothing", arguments: [
        "missingDataset", "wrongSample", "wrongRevision", "evidenceRef", "claimRef", "againstMissing", "supportedNoEvidence",
        "figureRef", "newTopicNoQuestion", "unknownTopic", "emptyDataset",
    ])
    func refusals(_ kind: String) throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let service = f.service()
        let first = try saved(service.save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        var draft = f.followUp(topicID: first.topic, firstUpdateID: first.update)
        var expected = ""
        switch kind {
        case "missingDataset": draft.evidence[0].datasets = [.init(id: "dst_nope", revision: 1)]; expected = "does not exist"
        case "wrongSample": draft.evidence[0].sampleUID = f.uids[1]; expected = "belongs to Sample"
        case "wrongRevision": draft.evidence[0].datasets[0].revision = 4; expected = "revision 1, not 4"
        case "evidenceRef": draft.claims[0].evidence = ["e99"]; expected = "e99"
        case "claimRef": draft.synthesis.known = [.init(updateID: nil, claimID: "c9")]; expected = "c9"
        case "againstMissing": draft.claims[0].against = [.init(updateID: "upd_nope", claimID: "c1")]; expected = "not an earlier update"
        case "supportedNoEvidence": draft.claims[0].evidence = []; expected = "cites no evidence"
        case "figureRef": draft.evidence[0].figures = ["fig_9"]; expected = "fig_9"
        case "newTopicNoQuestion": draft.topic = .init(id: nil, title: "t", question: " "); expected = "topic.question"
        case "unknownTopic": draft.topic.id = "top_nope"; expected = "does not exist"
        default: draft.evidence[0].datasets = []; expected = "names no Dataset"
        }
        let files = try f.snapshot()
        let result = try service.save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(result.state == "refused" && result.updateID == nil && result.written.isEmpty)
        #expect(result.problems.contains { $0.contains(expected) }, "\(result.problems)")
        #expect(try f.snapshot() == files)
    }

    @Test("An interrupted save leaves no half update; the next save lists a complete one and never duplicates it")
    func interruptedSave() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        struct Crash: Error {}
        // A new topic that crashes after staging: nothing is visible.
        var crashing = f.service()
        crashing.faultHook = { if $0 == .afterStaging { throw Crash() } }
        #expect(throws: Crash.self) { _ = try crashing.save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()) }
        #expect(try f.service().list().topics.isEmpty)
        #expect(!(try f.snapshot()).keys.contains { $0.hasPrefix("records/research/.partial") })

        let first = try saved(f.service().save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        // An update that crashes after the folder is in place but before topic.json lists it: not visible yet.
        var draft = f.week1(); draft.topic = .init(id: first.topic, title: nil, question: nil); draft.title = "Week 1, second look"
        draft.claims[0].change = .supports
        draft.claims[0].against = [.init(updateID: first.update, claimID: "c1")]
        var crashing2 = f.service()
        crashing2.faultHook = { if $0 == .afterUpdateMoved { throw Crash() } }
        #expect(throws: Crash.self) { _ = try crashing2.save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn()) }
        #expect(try f.service().show(topicID: first.topic)?.updates.count == 1)
        // Saving it again recovers the complete update and returns it, once.
        let again = try f.service().save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(again.state == "alreadyStored")
        let shown = try #require(try f.service().show(topicID: first.topic))
        #expect(shown.updates.count == 2 && shown.updates[1].id == again.updateID)
    }

    @Test("Damaged records are an error, never an empty list")
    func damagedIsAnError() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let first = try saved(f.service().save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let topicFile = f.root.appending(path: "records/research/\(first.topic)/topic.json")
        let updateFolder = f.root.appending(path: "records/research/\(first.topic)/updates/\(first.update)")
        let good = try Data(contentsOf: topicFile)

        try Data("{ not json".utf8).write(to: topicFile)
        #expect(throws: ResearchStoreError.self) { _ = try f.service().list() }
        try good.write(to: topicFile)
        #expect(try f.service().list().topics.count == 1)

        let moved = f.root.appending(path: "records/research/hidden-update")
        try FileManager.default.moveItem(at: updateFolder, to: moved)
        #expect(throws: ResearchStoreError.self) { _ = try f.service().show(topicID: first.topic) }
        #expect(throws: ResearchStoreError.self) { _ = try f.service().save(draft: f.followUp(topicID: first.topic, firstUpdateID: first.update), figuresFolder: nil, filling: ResearchEvidenceStandIn()) }
        try FileManager.default.moveItem(at: moved, to: updateFolder)
        #expect(try f.service().show(topicID: first.topic)?.updates.count == 1)
    }

    @Test("A Library held by another SpinLab refuses as readOnly with nothing written; a V1 Library is refused with a reason")
    func readOnlyAndV1() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let other = LibraryWriteLease(lockDirectory: f.leaseDirectory)
        guard case .readOnly = other.acquire(rootURL: f.root) else { Issue.record("the second lease should be read-only"); return }
        let files = try f.snapshot()
        let result = try f.service(lease: other).save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(result.state == "readOnly" && result.written.isEmpty && !result.problems.isEmpty)
        #expect(try f.snapshot() == files)
        #expect(try f.service(lease: other).list().topics.isEmpty, "reading needs no lease")

        let v1 = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_v1_\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: v1) }
        try FileManager.default.createDirectory(at: v1.appending(path: "_spinlab"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: v1.appending(path: "batches"), withIntermediateDirectories: true)
        try Data(#"{"version":1}"#.utf8).write(to: v1.appending(path: "_spinlab/layout_version.json"))
        let v1Result = try ResearchTopicService(rootURL: v1, assets: f.scenario.service, lease: LibraryWriteLease(lockDirectory: f.leaseDirectory))
            .save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(v1Result.state == "refused" && v1Result.problems.first == LibraryLayoutError.legacyLibrary.localizedDescription)
        #expect(!FileManager.default.fileExists(atPath: v1.appending(path: "records").path))
    }

    @Test("show reports a Dataset that was revised and one that is gone")
    func showFlagsRevisedAndMissing() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let first = try saved(f.service().save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let url = try T.writeFixture(seed: 9)
        let content = try AFMIBWStandardizationAdapter().standardize(sourceBytes: Data(contentsOf: url), originalFileName: url.lastPathComponent)[0].content
        _ = try f.scenario.service.reviseDataset(datasetID: f.datasetIDs[2], expectedRevision: 1, content: content, operationID: "rev", rootURL: f.root)
        _ = try f.scenario.store.moveSampleToTrash(sample: try f.sample(4), rootURL: f.root)

        let shown = try #require(try f.service().show(topicID: first.topic))
        let states = Dictionary(uniqueKeysWithValues: shown.datasets.map { ($0.evidenceID, $0) })
        #expect(states["e3"]?.state == "revised" && states["e3"]?.usedRevision == 1 && states["e3"]?.currentRevision == 2)
        #expect(states["e4"]?.state == "missing" && states["e4"]?.currentRevision == nil)
        #expect(states["e1"]?.state == "current")
    }

    @Test("Backup and restore carry the topics; deleting a Sample neither breaks on them nor deletes them")
    func backupRestoreAndDeletion() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let first = try saved(f.service().save(draft: f.week1(), figuresFolder: try f.figureFolder(sampleUID: f.uids[0], datasetID: f.datasetIDs[0]), filling: ResearchEvidenceStandIn()))
        let research = try f.snapshot().filter { $0.key.hasPrefix("records/research/") }
        #expect(research.keys.contains { $0.hasSuffix("/figures/fig_1.png") }, "\(research.keys)")

        let backups = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_backups_\(UUID().uuidString)", directoryHint: .isDirectory)
        let restored = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_restored_\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: backups); try? FileManager.default.removeItem(at: restored) }
        let backup = LibraryV2BackupService(lease: f.lease)
        let snapshot = try backup.createBackup(rootURL: f.root, backupDirectory: backups)
        _ = try backup.restore(backupURL: snapshot, to: restored)
        let back = try ResearchTopicFixture.snapshot(of: restored).filter { $0.key.hasPrefix("records/research/") }
        #expect(back == research)
        let restoredService = ResearchTopicService(rootURL: restored, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: f.lease)
        #expect(try restoredService.list().topics.count == 1)

        // Permanent deletion of Sample 1 (its Dataset goes with it): the topic stays and says the Dataset is gone.
        _ = try f.scenario.store.moveSampleToTrash(sample: try f.sample(1), rootURL: f.root)
        let plan = try f.scenario.service.planPermanentSampleDeletion(sampleUIDs: [f.uids[0]], rootURL: f.root)
        _ = try f.scenario.service.commitPermanentSampleDeletion(plan: plan, operationID: "del-1", rootURL: f.root)
        #expect(try f.snapshot().filter { $0.key.hasPrefix("records/research/") } == research)
        let shown = try #require(try f.service().show(topicID: first.topic))
        #expect(shown.datasets.first { $0.evidenceID == "e1" }?.state == "missing")
        #expect(shown.updates[0].figures.count == 2, "the frozen figures stay")
    }

    @Test("Figures from a prepared folder are stored with the update; a bad figure file refuses the save")
    func figures() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let folder = try f.figureFolder(sampleUID: f.uids[0], datasetID: f.datasetIDs[0])
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try saved(f.service().save(draft: f.week1(), figuresFolder: folder, filling: ResearchEvidenceStandIn()))
        let shown = try #require(try f.service().show(topicID: first.topic))
        #expect(shown.updates[0].figures.map(\.image) == ["figures/fig_1.png", "figures/fig_2.png"])
        #expect(shown.updates[0].coverage.count == 2 && shown.updates[0].inputs.analyzed == 1)
        for figure in shown.updates[0].figures {
            let base = f.root.appending(path: "records/research/\(first.topic)/updates/\(first.update)")
            #expect(FileManager.default.fileExists(atPath: base.appending(path: figure.image).path))
            #expect(FileManager.default.fileExists(atPath: base.appending(path: figure.data).path))
        }
        // A different figure set is different content.
        try Data("not a png".utf8).write(to: folder.appending(path: "f1.png"))
        var next = f.week1(); next.topic = .init(id: first.topic, title: nil, question: nil)
        let before = try f.snapshot()
        let refused = try f.service().save(draft: next, figuresFolder: folder, filling: ResearchEvidenceStandIn())
        #expect(refused.state == "refused" && refused.problems.contains { $0.contains("not a PNG") })
        #expect(try f.snapshot() == before)
        // Zero figures is valid.
        #expect(try f.service().save(draft: f.secondTopic(), figuresFolder: nil, filling: ResearchEvidenceStandIn()).state == "saved")
    }

    @Test("A second topic for the same question is never created; same title and content returns the stored update")
    func sameQuestionIsOneTopic() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let service = f.service()
        let first = try saved(service.save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let files = try f.snapshot()

        var retitled = f.week1(); retitled.topic.title = "Another title"
        let r1 = try service.save(draft: retitled, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(r1.state == "refused" && r1.problems.contains { $0.contains(first.topic) && $0.contains("AHE sign at 30 K") }, "\(r1.problems)")

        var other = f.week1(); other.title = "Different content"
        let r2 = try service.save(draft: other, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(r2.state == "refused" && r2.problems.contains { $0.contains(first.topic) }, "\(r2.problems)")

        // An invalid draft is never answered with the stored update.
        var broken = f.week1(); broken.claims[0].evidence = ["e99"]
        #expect(try service.save(draft: broken, figuresFolder: nil, filling: ResearchEvidenceStandIn()).state == "refused")

        let same = try service.save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(same.state == "alreadyStored" && same.updateID == first.update)
        #expect(try service.list().topics.count == 1)
        #expect(try f.snapshot() == files)
    }

    @Test("A claim needs evidence unless it is uncertain or withdrawn with a stated limit; a refused draft leaves no topic", arguments: [
        "conflicting", "uncertainNoLimit", "withdrawnNoLimit",
    ])
    func claimEvidenceRules(_ kind: String) throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        var draft = f.week1()
        draft.claims[0].evidence = []
        draft.claims[0].limits = []
        draft.evidence = []
        draft.claims[0].state = kind == "conflicting" ? .conflicting : kind == "uncertainNoLimit" ? .uncertain : .withdrawn
        let files = try f.snapshot()
        let result = try f.service().save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(result.state == "refused" && !result.problems.isEmpty, "\(result.problems)")
        #expect(try f.snapshot() == files)
        #expect(!(try f.snapshot()).keys.contains { $0.hasPrefix("records/research") })
        // With a stated limit an uncertain claim needs no evidence.
        draft.claims[0].state = .uncertain
        draft.claims[0].limits = ["No Dataset yet"]
        #expect(try f.service().save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn()).state == "saved")
    }

    @Test("References to an update resolve only inside the same topic")
    func referencesStayInTopic() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let service = f.service()
        let first = try saved(service.save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let other = try saved(service.save(draft: f.secondTopic(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let files = try f.snapshot()
        var against = f.followUp(topicID: other.topic, firstUpdateID: first.update)
        let r1 = try service.save(draft: against, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(r1.state == "refused" && r1.problems.contains { $0.contains("not an earlier update") }, "\(r1.problems)")
        against = f.followUp(topicID: other.topic, firstUpdateID: other.update)
        against.claims[0].against = []; against.claims[0].change = .new
        against.synthesis.known = [.init(updateID: first.update, claimID: "c1")]
        let r2 = try service.save(draft: against, figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(r2.state == "refused" && r2.problems.contains { $0.contains("synthesis.known") }, "\(r2.problems)")
        #expect(try f.snapshot() == files)
    }

    @Test("Recovery looks only at update-ID folders: a foreign entry is reported and left alone, a damaged update folder is an error")
    func recoveryOnlyTouchesUpdateFolders() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let first = try saved(f.service().save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let updates = f.root.appending(path: "records/research/\(first.topic)/updates")
        let stray = updates.appending(path: "notes-by-hand", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: stray.appending(path: "a.txt"))

        let result = try f.service().save(draft: f.followUp(topicID: first.topic, firstUpdateID: first.update), figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(result.state == "saved" && result.problems.contains { $0.contains("notes-by-hand") }, "\(result.problems)")
        #expect(FileManager.default.fileExists(atPath: stray.appending(path: "a.txt").path))
        #expect(try f.service().show(topicID: first.topic)?.updates.count == 2)

        let damaged = updates.appending(path: "upd_0123456789abcdef", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
        var next = f.followUp(topicID: first.topic, firstUpdateID: first.update); next.title = "Third look"
        #expect(throws: ResearchStoreError.self) { _ = try f.service().save(draft: next, figuresFolder: nil, filling: ResearchEvidenceStandIn()) }
        do { _ = try f.service().save(draft: next, figuresFolder: nil, filling: ResearchEvidenceStandIn()) } catch { #expect("\(error.localizedDescription)".contains("upd_0123456789abcdef")) }
    }

    @Test("Every gap in a draft or its figure folder is refused with a reason and writes nothing")
    func refusedDraftsWriteNothing() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let service = f.service()
        let before = try f.snapshot()
        let cases: [(String, String, (inout ResearchDraft) -> Void)] = [
            ("no claims", "at least one claim", { $0.claims = []; $0.synthesis = .init() }),
            ("empty title", "title is empty", { $0.title = "  " }),
            ("empty summary", "summary is empty", { $0.summary = "" }),
            ("empty question", "needs topic.title and topic.question", { $0.topic.question = " " }),
            ("empty topic title", "needs topic.title and topic.question", { $0.topic.title = nil }),
            ("duplicate claim id", "used more than once", { $0.claims.append($0.claims[0]) }),
            ("duplicate evidence id", "used more than once", { $0.evidence.append($0.evidence[0]) }),
            ("synthesis empty", "synthesis is empty", { $0.synthesis = .init(next: ["x"]) }),
            ("synthesis names missing claim", "synthesis.known", { $0.synthesis.known = [.init(updateID: nil, claimID: "nope")] }),
            ("supported without evidence", "cites no evidence", { $0.claims[0].evidence = [] }),
            ("evidence not in draft", "not in evidence", { $0.claims[0].evidence = ["e99"] }),
        ]
        for (name, expected, change) in cases {
            var draft = f.week1()
            change(&draft)
            let result = try service.save(draft: draft, figuresFolder: nil, filling: ResearchEvidenceStandIn())
            #expect(result.state == "refused" && result.problems.contains { $0.contains(expected) }, "\(name): \(result.problems)")
        }

        // Unknown enum values do not decode, so the command refuses the file before any save.
        let json = String(decoding: try ResearchTopicStore.makeEncoder().encode(f.week1()), as: UTF8.self)
        let broken = json.replacingOccurrences(of: "\"supported\"", with: "\"probably\"")
        #expect(broken != json)
        #expect(throws: (any Error).self) { _ = try JSONDecoder().decode(ResearchDraft.self, from: Data(broken.utf8)) }

        // Figure folder gaps.
        func folder() throws -> URL { try f.figureFolder(sampleUID: f.uids[0], datasetID: f.datasetIDs[0]) }
        let missing = try folder()
        try FileManager.default.removeItem(at: missing.appending(path: "f1.png"))
        var r = try service.save(draft: f.week1(), figuresFolder: missing, filling: ResearchEvidenceStandIn())
        #expect(r.state == "refused" && r.problems.contains { $0.contains("f1.png") }, "\(r.problems)")
        let absent = try folder()
        let manifestURL = absent.appending(path: "figures.json")
        var set = try JSONDecoder().decode(ResearchFigureSet.self, from: Data(contentsOf: manifestURL))
        set.coverage[0].figures = ["fig_9"]
        try ResearchTopicStore.makeEncoder().encode(set).write(to: manifestURL)
        r = try service.save(draft: f.week1(), figuresFolder: absent, filling: ResearchEvidenceStandIn())
        #expect(r.state == "refused" && r.problems.contains { $0.contains("fig_9") }, "\(r.problems)")
        set.coverage[0].figures = ["fig_1"]
        set.inputs.selected = 5
        try ResearchTopicStore.makeEncoder().encode(set).write(to: manifestURL)
        r = try service.save(draft: f.week1(), figuresFolder: absent, filling: ResearchEvidenceStandIn())
        #expect(r.state == "refused" && r.problems.contains { $0.contains("selected") }, "\(r.problems)")
        #expect(try f.snapshot() == before)
    }

    @Test("A complete update that does not follow the topic is reported by name and left alone")
    func unchainedUpdateIsReported() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let first = try saved(f.service().save(draft: f.week1(), figuresFolder: nil, filling: ResearchEvidenceStandIn()))
        let updates = f.root.appending(path: "records/research/\(first.topic)/updates")
        // A readable copy of the first update under another ID: complete, but it does not continue the chain.
        let copyID = "upd_fedcba9876543210"
        let copy = updates.appending(path: copyID, directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: updates.appending(path: first.update), to: copy)
        let file = copy.appending(path: "update.json")
        let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: first.update, with: copyID)
        try Data(text.utf8).write(to: file)
        let result = try f.service().save(draft: f.followUp(topicID: first.topic, firstUpdateID: first.update), figuresFolder: nil, filling: ResearchEvidenceStandIn())
        #expect(result.state == "saved" && result.problems.contains { $0.contains(copyID) }, "\(result.problems)")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try f.service().show(topicID: first.topic)?.updates.count == 2)
    }
}
