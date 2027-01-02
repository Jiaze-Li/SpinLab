import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #666 part G: `topics submit`, the one entry from a draft and a Dataset selection to a saved (and, when authorized,
/// published) update. Synthetic data only; the scripted run with the real binary is `scripts/research_e2e.py`.
@Suite("Research topics: one entry", .rulesGlobalState)
struct ResearchTopicSubmitTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests

    struct World {
        let e: P2a.Env
        let scratch: URL
        let reference: String
        let device: String
        let lease: LibraryWriteLease

        static func make() throws -> World {
            let e = try R.env()
            let a = try T().add(e, device: "0deg", csv: T.csv())
            let b = try T().add(e, device: "30deg", csv: T.csv())
            let scratch = FileManager.default.temporaryDirectory.appending(path: "SpinLab_submit_\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let lease = LibraryWriteLease(lockDirectory: scratch.appending(path: "lease", directoryHint: .isDirectory))
            return World(e: e, scratch: scratch, reference: a.dataset, device: b.dataset, lease: lease)
        }

        func cleanup() { lease.release(); try? FileManager.default.removeItem(at: scratch); R.P.cleanup(e) }

        /// A draft with one claim and one 30° evidence item that names no figure.
        func draft(topic: ResearchDraft.Target? = nil, evidenceFigures: [String] = [], withEvidence: Bool = true) -> ResearchDraft {
            let evidence = ResearchEvidence(
                id: "e1", sampleUID: e.s.uidA, sample: nil, device: "30deg", harmonic: 3, temperatureK: 30, currentRmsA: 0.002, frequencyHz: nil,
                datasets: [.init(id: device, revision: 1)], quantity: "R_AHE", method: "HFE", value: 0.002, unit: "Ω", figures: evidenceFigures
            )
            return ResearchDraft(
                topic: topic ?? .init(id: nil, title: "Submit example", question: "Does the 30° device give 2 mΩ?"),
                kind: .newMeasurement, title: "First look", summary: "The 30° device gives 2 mΩ.", author: .init(kind: "agent", name: "submit-test"),
                claims: [.init(id: "c1", text: "R_AHE(3ω) of the 30° device is 2 mΩ.", state: withEvidence ? .supported : .uncertain, change: .new,
                               limits: ["one Sample"], evidence: withEvidence ? ["e1"] : [])],
                synthesis: .init(known: withEvidence ? [.init(updateID: nil, claimID: "c1")] : [], uncertain: withEvidence ? [] : [.init(updateID: nil, claimID: "c1")]),
                evidence: withEvidence ? [evidence] : []
            )
        }

        func run(
            _ words: [String], publishDirectory: URL? = nil, progress: @escaping @Sendable (String) -> Void = { _ in }
        ) throws -> (output: String?, exitCode: Int32) {
            var environment = InboxAgentCommandLine.Environment()
            environment.configureRules = { "seeded" }
            environment.isolation = nil
            environment.lease = lease
            environment.topicSaveRequestsDirectory = scratch.appending(path: "requests", directoryHint: .isDirectory)
            environment.topicSaveWaitTimeout = 0.2
            environment.progress = progress
            environment.researchPublishDirectory = publishDirectory ?? scratch.appending(path: "publish", directoryHint: .isDirectory)
            return try InboxAgentCommandLine.run(
                command: "topics", arguments: ["SpinLab", "--inbox-agent", "topics", "submit"] + words + ["--library", e.root.path], environment: environment
            )
        }

        func write(_ draft: ResearchDraft, name: String = "draft.json") throws -> URL {
            let url = scratch.appending(path: name)
            try ResearchTopicStore.makeEncoder().encode(draft).write(to: url)
            return url
        }
    }

    static func decode(_ out: (output: String?, exitCode: Int32)) throws -> ResearchSubmitResult {
        try JSONDecoder().decode(ResearchSubmitResult.self, from: Data(try #require(out.output).utf8))
    }

    @Test("Figures, coverage and save in one command; without an authorization it stays local with the reason; again it adds nothing")
    func submitSavesAndStaysLocal() throws {
        let w = try World.make(); defer { w.cleanup() }
        let draft = try w.write(w.draft())
        let before = try T().snapshot(w.e.root).filter { !$0.key.contains("/records/research/") }

        let first = try w.run(["--draft", draft.path, "--sample", w.e.s.uidA])
        let result = try Self.decode(first)
        #expect(first.exitCode == 0 && result.state == "localOnly" && result.step == "done", "\(result)")
        #expect(result.reason?.contains("No publish authorization") == true && result.topicLink == nil)
        #expect(result.save?.state == "saved" && result.save?.writer == "command" && result.save?.topicCreated == true)
        #expect(result.inputs?.selected == 2 && result.inputs?.analyzed == 2 && result.inputs?.notAnalyzed.isEmpty == true)
        let coverage = try #require(result.coverage)
        #expect(coverage.total == 3 && coverage.byState["drawn"] == 3 && coverage.notDrawn.isEmpty)
        #expect((result.figures?.images ?? 0) > 0 && result.figures?.state == "done" && result.analysis == "done")

        // The update is what SpinLab drew: figures and coverage are in it, and the evidence got its figures.
        let topicID = try #require(result.topicID), updateID = try #require(result.updateID)
        let stored = try JSONDecoder().decode(ResearchUpdate.self, from: Data(contentsOf: w.e.root.appending(path: "records/research/\(topicID)/updates/\(updateID)/update.json")))
        #expect(stored.figures.count == result.figures?.images && stored.coverage.count == 3)
        #expect(stored.evidence[0].figures.count == 1, "the processed loops of 3ω at 30 K that show the 30° device: \(stored.evidence[0].figures)")
        #expect(stored.samples.first?.webSampleID == w.e.s.sampleA.id)
        #expect(result.evidenceWithoutFigure.isEmpty && result.retryable == nil)
        // Every figure leads back to its Dataset revision, method and parameters, and says SpinLab drew it (#693).
        #expect(stored.figures.allSatisfy { $0.origin?.source == "spinlab" && $0.origin?.tool == "topics submit" && !$0.datasets.isEmpty })
        #expect(stored.figures.allSatisfy { $0.origin?.parameters["views"] != nil && $0.origin?.parameters["kind"] == $0.kind.rawValue })
        let third = try #require(stored.figures.first { $0.harmonic == 3 && $0.view.rawValue == "processed" })
        #expect(third.origin?.parameters["harmonicReport"] == "v1")
        let sidecar = w.e.root.appending(path: "records/research/\(topicID)/updates/\(updateID)/\(third.data)")
        let values = try JSONDecoder().decode(ThreeOmegaStandardFigureContract.FigureData.self, from: Data(contentsOf: sidecar))
        let supplement = try #require(values.harmonicReport)
        #expect(supplement.component == "X")
        #expect(Set(supplement.traces.map(\.device)) == ["0deg", "30deg"])
        // Computing it again from the same Datasets finds no change, in the harmonic reports either; a stored number that differs is found.
        func recompute() throws -> ThreeOmegaResearchRecompute.Report {
            try ThreeOmegaResearchRecompute.run(topicID: topicID, updateID: updateID, rootURL: w.e.root, service: LibraryAssetService(libraryStore: LibraryStore()))
        }
        let same = try recompute()
        #expect(same.changes.isEmpty && same.checked.figures == stored.figures.count, "\(same.changes)")
        #expect(!same.notCompared.contains { $0.contains("harmonic report") }, "\(same.notCompared)")
        let original = try Data(contentsOf: sidecar)
        var altered = values
        let trace = supplement.traces[0]
        altered.harmonicReport = .init(component: supplement.component, traces: [.init(
            device: trace.device, datasetID: trace.datasetID, revision: trace.revision, fieldT: trace.fieldT, volts: trace.volts.map { $0 * 1.01 }
        )] + supplement.traces.dropFirst(), pairs: supplement.pairs)
        try JSONEncoder().encode(altered).write(to: sidecar)
        #expect(try recompute().changes.map(\.quantity) == ["display voltage traces"])
        try original.write(to: sidecar)
        // The default answer carries IDs, counts and links, no paths of this Mac and no data columns (#693).
        let answer = try #require(first.output)
        #expect(!answer.contains(w.e.root.path) && !answer.contains(w.scratch.path) && !answer.contains("\"x\""))
        print("SUBMIT-MEASURE answerBytes=\(answer.utf8.count) calls=1 coverageDrawn=\(coverage.byState["drawn"] ?? 0)/\(coverage.total) figures=\(result.figures?.images ?? 0)")

        // The same command again: the stored update, no second one.
        let again = try Self.decode(try w.run(["--draft", draft.path, "--sample", w.e.s.uidA]))
        #expect(again.save?.state == "alreadyStored" && again.updateID == updateID && again.save?.filesWritten == 0)

        // Nothing but research records was written.
        #expect(try T().snapshot(w.e.root).filter { !$0.key.contains("/records/research/") } == before)
    }

    @Test("Every step says that it started, apart from the answer, and the answer tells how long each took")
    func progressOfTheSteps() throws {
        let w = try World.make(); defer { w.cleanup() }
        let lines = Lines()
        let result = try Self.decode(try w.run(["--draft", try w.write(w.draft()).path, "--sample", w.e.s.uidA], progress: lines.add))
        #expect(lines.all == ["SpinLab [1/3] 正在画图", "SpinLab [2/3] 正在保存", "SpinLab [3/3] 正在发布并检查网页"], "\(lines.all)")
        #expect(result.stepSeconds.map { $0.keys.sorted() } == ["figures", "publish", "save"] && result.figures?.images ?? 0 > 0)

        // Inside a long step: the count and the time, until the step is over.
        let long = Lines()
        let progress = AgentProgress([.init(key: "a", text: "正在画图")], interval: 3600, write: long.add)
        progress.begin("a")
        progress.count(64, 156)
        progress.beat()
        #expect(long.all.first == "SpinLab [1/1] 正在画图" && long.all.dropFirst().first?.hasPrefix("SpinLab [1/1] 正在画图，64/156，已 ") == true, "\(long.all)")
        #expect(progress.finish().keys.sorted() == ["a"])
        progress.beat()
        #expect(long.all.count == 2, "silent once it is over")
    }

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        var all: [String] { lock.withLock { lines } }
        @Sendable func add(_ line: String) { lock.withLock { lines.append(line) } }
    }

    @Test("Evidence that matched no drawn figure is listed with why, instead of going out with zero figures unnoticed")
    func unmatchedEvidenceIsListed() throws {
        let w = try World.make(); defer { w.cleanup() }
        // Only the 30° device is selected: with nothing to compare it with, no loop figure is drawn.
        let result = try Self.decode(try w.run(["--draft", try w.write(w.draft()).path, "--dataset", w.device]))
        #expect(result.save?.state == "saved")
        #expect(result.evidenceWithoutFigure.map(\.evidenceID) == ["e1"])
        #expect(result.evidenceWithoutFigure.first?.reason.contains("matched") == true)
    }

    @Test("A draft that only selects gets SpinLab's numbers and the figures of its Dataset; a wrong condition saves nothing")
    func selectionOnly() throws {
        let w = try World.make(); defer { w.cleanup() }
        var draft = w.draft()
        draft.evidence[0] = .init(id: "e1", sampleUID: w.e.s.uidA, harmonic: 3, datasets: [.init(id: w.device, revision: nil)], quantity: "R_AHE", method: "HFE")
        func run(_ draft: ResearchDraft) throws -> ResearchSubmitResult { try Self.decode(try w.run(["--draft", try w.write(draft).path, "--sample", w.e.s.uidA])) }
        var wrong = draft
        wrong.evidence[0].temperatureK = 99
        let refused = try run(wrong)
        #expect(refused.state == "notSaved" && refused.save?.problems.contains { $0.contains("99 K") } == true, "\(refused)")
        // The evidence names its Sample, so the same selection need not be given: the coverage is that of the whole Sample.
        let result = try Self.decode(try w.run(["--draft", try w.write(draft).path]))
        #expect(result.save?.state == "saved" && result.evidenceWithoutFigure.isEmpty && result.selection == "evidence", "\(result)")
        #expect(result.inputs?.selected == 2 && result.coverage?.total == 3)
        let url = w.e.root.appending(path: "records/research/\(try #require(result.topicID))/updates/\(try #require(result.updateID))/update.json")
        let item = try JSONDecoder().decode(ResearchUpdate.self, from: Data(contentsOf: url)).evidence[0]
        #expect(T().close(item.value, 0.002) && item.device == "30deg" && item.computed?.signal == "3ω X" && item.figures.count == 1, "\(item)")
        #expect(try run(draft).save?.state == "alreadyStored")
    }

    @Test("An update with a temperature where only one device was measured: recomputed right after saving it is unchanged")
    func loneDeviceIsRecomputed() throws {
        let w = try World.make(); defer { w.cleanup() }
        let added = try T().add(w.e, device: "0deg", csv: T.csv(temperature: "70"), temperature: "70")
        let lone = added.dataset
        let result = try Self.decode(try w.run(["--draft", try w.write(w.draft()).path, "--sample", w.e.s.uidA]))
        let topicID = try #require(result.topicID)
        let url = w.e.root.appending(path: "records/research/\(topicID)/updates/\(try #require(result.updateID))/update.json")
        func stored() throws -> ResearchUpdate { try JSONDecoder().decode(ResearchUpdate.self, from: Data(contentsOf: url)) }
        func recompute() throws -> ThreeOmegaResearchRecompute.Report {
            try ThreeOmegaResearchRecompute.run(topicID: topicID, updateID: nil, rootURL: w.e.root, service: w.e.service)
        }
        var update = try stored()
        #expect(update.coverage.count == 6 && !update.figures.flatMap(\.datasets).contains { $0.id == lone }, "the 70 K loop is in no figure")
        let report = try recompute()
        #expect(report.state == "unchanged" && report.checked.coverageRows == 6 && report.checked.evidence == 1, "\(report.changes) \(report.notCompared)")
        // Revised after the save: its rows look the same, but nobody can say they rest on the same data. Revised before it: no alarm.
        let correction = try w.e.service.datasetCorrectionState(sourceID: added.source, rootURL: w.e.root)
        let receipt = correction.profiles.lazy.compactMap { profile in
            try? w.e.service.correctSourceAndReviseDataset(
                .init(
                    sourceID: added.source, datasetID: lone, sampleUID: w.e.s.uidA, expectedRevision: 1, expectedContextDigest: correction.contextDigest,
                    conditions: ["frequency": "317.3"], profileID: profile.id, profileHash: profile.contentHash
                ),
                adapter: DelimitedTextStandardizationAdapter(), operationID: "revise-\(profile.id)", rootURL: w.e.root
            )
        }.first
        #expect(receipt?.revision == 2)
        update.createdAt = "2020-01-01T00:00:00Z"
        try ResearchTopicStore.makeEncoder().encode(update).write(to: url)
        let revised = try recompute()
        #expect(revised.state == "partial" && revised.changes.isEmpty && revised.notCompared.count == 1 && revised.notCompared[0].contains(lone), "\(revised.notCompared)")
        update.createdAt = "2099-01-01T00:00:00Z"
        try ResearchTopicStore.makeEncoder().encode(update).write(to: url)
        #expect(try recompute().state == "unchanged")
        // Its revision is not recorded, so a row that differs is not blamed on the computation.
        let row = try #require(update.coverage.firstIndex { $0.figures.isEmpty && $0.harmonic == 3 })
        update.coverage[row].state = .readFailure
        try ResearchTopicStore.makeEncoder().encode(update).write(to: url)
        let differs = try recompute()
        #expect(differs.state == "partial" && differs.changes.isEmpty && differs.notCompared.contains { $0.contains("was readFailure") }, "\(differs)")
    }

    @Test("Without a selection the update is judgement only: no figures, no analysis")
    func judgementOnly() throws {
        let w = try World.make(); defer { w.cleanup() }
        let out = try w.run(["--draft", try w.write(w.draft(withEvidence: false)).path])
        let result = try Self.decode(out)
        #expect(out.exitCode == 0 && result.state == "localOnly" && result.figures == nil && result.coverage == nil && result.inputs == nil)
        #expect(result.analysis == "notRun" && result.selection == nil, "saved is not analysed")
        let stored = try JSONDecoder().decode(ResearchUpdate.self, from: Data(contentsOf: w.e.root.appending(path: "records/research/\(try #require(result.topicID))/updates/\(try #require(result.updateID))/update.json")))
        #expect(stored.figures.isEmpty && stored.coverage.isEmpty)
    }

    @Test("A refused draft names the step, keeps nothing and exits 3; a selection of nothing readable is not guessed")
    func refusedDraftAndBadWords() throws {
        let w = try World.make(); defer { w.cleanup() }
        var bad = w.draft()
        bad.evidence[0].datasets[0].revision = 9
        let out = try w.run(["--draft", try w.write(bad).path, "--sample", w.e.s.uidA])
        let result = try Self.decode(out)
        #expect(out.exitCode == 3 && result.state == "notSaved" && result.step == "save" && result.save?.state == "refused" && result.reason?.isEmpty == false)
        #expect(!FileManager.default.fileExists(atPath: w.e.root.appending(path: "records/research").path)
                || ((try? FileManager.default.contentsOfDirectory(atPath: w.e.root.appending(path: "records/research").path)) ?? []).isEmpty)
        #expect(throws: AppError.self) { _ = try w.run([]) }
        #expect(throws: AppError.self) { _ = try w.run(["--draft", "x.json", "--bogus", "1"]) }
        #expect(throws: AppError.self) { _ = try w.run(["--draft", "x.json", "--views", "sideways"]) }
    }

    @Test("Evidence that names no figure gets the loop figures of its Sample, harmonic, temperature and device; named figures are kept")
    func attachesFigures() {
        func figure(_ id: String, kind: ResearchFigureKind = .loopOverlay, harmonic: Int = 3, temperature: Double? = 30, device: String? = "30deg", sample: String = "s1") -> ResearchFigure {
            .init(id: id, kind: kind, view: .raw, sampleUID: sample, harmonic: harmonic, temperatureK: temperature, device: device, image: "a.png", data: "a.json")
        }
        func evidence(figures: [String] = [], device: String? = "30deg", temperature: Double? = 30) -> ResearchEvidence {
            .init(id: "e", sampleUID: "s1", sample: nil, device: device, harmonic: 3, temperatureK: temperature, currentRmsA: nil, frequencyHz: nil,
                  datasets: [], figures: figures)
        }
        let figures = [figure("a"), figure("b", harmonic: 2), figure("c", temperature: 70), figure("d", device: "60deg"), figure("e", sample: "s2"),
                       figure("f", kind: .raheVsT, temperature: nil), figure("g", temperature: 30.1)]
        #expect(ResearchSubmitCommand.attachingFigures(to: [evidence()], from: figures)[0].figures == ["a", "g"])
        #expect(ResearchSubmitCommand.attachingFigures(to: [evidence(figures: ["c"])], from: figures)[0].figures == ["c"])
        #expect(ResearchSubmitCommand.attachingFigures(to: [evidence(device: nil)], from: figures)[0].figures.isEmpty, "nothing is guessed without a device")
        #expect(ResearchSubmitCommand.attachingFigures(to: [evidence(temperature: nil)], from: figures)[0].figures.isEmpty)
        // Left to SpinLab, they are found by Dataset and harmonic.
        var drawn = figures
        for index in drawn.indices where ["a", "b", "c", "f"].contains(drawn[index].id) { drawn[index].datasets = [.init(id: "ds", revision: 1)] }
        var selected = evidence(temperature: nil)
        selected.datasets = [.init(id: "ds", revision: nil)]
        #expect(ResearchSubmitCommand.attachingFigures(to: [selected], from: drawn)[0].figures == ["a", "c"])
    }

    @Test("A hand-written draft may leave out a list it has nothing for")
    func leanDraft() throws {
        let json = """
        {"schema":"spinlab.research-draft/v1","topic":{"title":"T","question":"Q?"},"kind":"newMeasurement","title":"t","summary":"s",
         "author":{"kind":"agent","name":"a"},
         "claims":[{"id":"c1","text":"x","state":"uncertain","change":"new","limits":["none yet"]}],
         "synthesis":{"uncertain":[{"claimID":"c1"}]},
         "evidence":[{"id":"e1","sampleUID":"s","datasets":[{"id":"d","revision":1}]}]}
        """
        let draft = try JSONDecoder().decode(ResearchDraft.self, from: Data(json.utf8))
        #expect(draft.claims[0].against.isEmpty && draft.claims[0].evidence.isEmpty && draft.synthesis.known.isEmpty && draft.synthesis.next.isEmpty)
        #expect(draft.evidence[0].figures.isEmpty && draft.evidence[0].parameters.isEmpty && draft.evidence[0].value == nil)
        // What is stored always has every field.
        let stored = String(decoding: try ResearchTopicStore.makeEncoder().encode(draft.claims[0]), as: UTF8.self)
        #expect(stored.contains("\"against\"") && stored.contains("\"counterEvidence\""))
    }

    @Test("A folder under /private/var and a file not yet written in it are inside; links and neighbours are not")
    func insideUnderThePrivateAlias() throws {
        let fm = FileManager.default
        let folder = URL(fileURLWithPath: "/private" + fm.temporaryDirectory.path, isDirectory: true)
            .appending(path: "SpinLab_inside_\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        #expect(ResearchTopicStore.isInside(folder.appending(path: "figures/a.json"), of: folder))
        #expect(!ResearchTopicStore.isInside(folder.appending(path: "../a.json"), of: folder))
        #expect(!ResearchTopicStore.isInside(URL(fileURLWithPath: folder.path + "-next/a.json"), of: folder))
        let outside = fm.temporaryDirectory.appending(path: "SpinLab_outside_\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: outside) }
        try Data("x".utf8).write(to: outside.appending(path: "secret.json"))
        try fm.createSymbolicLink(at: folder.appending(path: "link.json"), withDestinationURL: outside.appending(path: "secret.json"))
        #expect(!ResearchTopicStore.isInside(folder.appending(path: "link.json"), of: folder), "a link out of the folder is not inside it")
    }

    @Test("The result's exit code: finished as authorized is 0, unfinished but saved is 1, nothing saved is 3")
    func exitCodes() {
        func code(_ state: String) -> Int32 { ResearchSubmitResult(state: state, step: "x").exitCode }
        #expect(code("pageVerified") == 0 && code("localOnly") == 0)
        #expect(code("pushed") == 1 && code("savedLocally") == 1)
        #expect(code("notSaved") == 3)
    }
}
