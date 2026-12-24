import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #692: the evidence numbers of a research update are computed by SpinLab from the Dataset the agent names. Synthetic data
/// only, with the hand computation of `ThreeOmegaReadOnlyAnalysisTests` (1ω 3 Ω, 2ω 1 mΩ, 3ω 2 mΩ at 30 K, 2 mA, 317.3 Hz).
@Suite("Research evidence: SpinLab fills the numbers", .rulesGlobalState)
struct ResearchEvidenceFillingTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests
    typealias E = ThreeOmegaResearchEvidence
    typealias X = ThreeOmegaResearchRecompute

    struct World {
        let e: P2a.Env
        let scratch: URL
        let lease: LibraryWriteLease

        static func make() throws -> World {
            let e = try R.env()
            let scratch = FileManager.default.temporaryDirectory.appending(path: "SpinLab_filling_\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let lease = LibraryWriteLease(lockDirectory: scratch.appending(path: "lease", directoryHint: .isDirectory))
            #expect(lease.acquire(rootURL: e.root) == .writable)
            return World(e: e, scratch: scratch, lease: lease)
        }

        func cleanup() { lease.release(); try? FileManager.default.removeItem(at: scratch); R.P.cleanup(e) }

        func add(_ device: String = "30deg", _ csv: Data = T.csv(), temperature: String = "30") throws -> String {
            try T().add(e, device: device, csv: csv, temperature: temperature).dataset
        }

        /// An item as an agent selects it: no number, no condition, no revision.
        func pick(_ dataset: String, _ harmonic: Int? = 3, _ quantity: String? = "R_AHE", _ method: String? = "HFE", id: String = "e1") -> ResearchEvidence {
            .init(id: id, sampleUID: e.s.uidA, harmonic: harmonic, datasets: [.init(id: dataset, revision: nil)], quantity: quantity, method: method)
        }

        func draft(_ evidence: [ResearchEvidence], topic: String? = nil, summary: String = "Read once.") -> ResearchDraft {
            .init(
                topic: topic.map { .init(id: $0) } ?? .init(title: "Filling example", question: "Which numbers does SpinLab give?"),
                kind: .newMeasurement, title: "First look", summary: summary, author: .init(kind: "agent", name: "filling-test"),
                claims: [.init(id: "c1", text: "The loops were read.", state: .supported, change: .new, evidence: evidence.map(\.id))],
                synthesis: .init(known: [.init(updateID: nil, claimID: "c1")]), evidence: evidence
            )
        }

        var service: ResearchTopicService { .init(rootURL: e.root, assets: e.service, lease: lease) }

        func save(_ draft: ResearchDraft, filling: any ResearchEvidenceFilling = E.Filling()) throws -> ResearchSaveResult {
            try service.save(draft: draft, figuresFolder: nil, filling: filling)
        }

        func update(_ result: ResearchSaveResult) throws -> ResearchUpdate {
            #expect(result.state == "saved", "\(result.problems)")
            let topicID = try #require(result.topicID)
            return try #require(try service.show(topicID: topicID)?.updates.first { $0.id == result.updateID })
        }

        func count(_ topicID: String) throws -> Int { try #require(try service.show(topicID: topicID)).updates.count }

        /// Rewrites a stored update: stands in for a result of older code or of another revision.
        func tamper(_ result: ResearchSaveResult, _ change: (inout ResearchUpdate) -> Void) throws {
            let topicID = try #require(result.topicID), updateID = try #require(result.updateID)
            let url = e.root.appending(path: "records/research/\(topicID)/updates/\(updateID)/update.json")
            var update = try JSONDecoder().decode(ResearchUpdate.self, from: Data(contentsOf: url))
            change(&update)
            try ResearchTopicStore.makeEncoder().encode(update).write(to: url, options: .atomic)
        }

        func recompute(_ result: ResearchSaveResult) throws -> X.Report {
            try X.run(topicID: try #require(result.topicID), updateID: result.updateID, rootURL: e.root, service: e.service)
        }

        /// Refused, with every text in the problems, and not one byte of the Library changed.
        func expectRefused(_ evidence: ResearchEvidence, saying texts: String...) throws {
            let before = try T().snapshot(e.root)
            let result = try save(draft([evidence]))
            #expect(result.state == "refused", "\(evidence)")
            for text in texts { #expect(result.problems.joined(separator: "\n").contains(text), "\(text): \(result.problems)") }
            #expect(try T().snapshot(e.root) == before)
        }
    }

    // MARK: Filled

    @Test("A draft with selections only: stored numbers are those of analyze extract, with unit, measured conditions, revision, signal and algorithm")
    func filledAsExtracted() throws {
        let w = try World.make(); defer { w.cleanup() }
        // A rippled loop: HFE and WA are different numbers.
        let dataset = try w.add("30deg", T.csv(noise: 0.05))
        var items: [ResearchEvidence] = []
        for n in 1...3 {
            items += [w.pick(dataset, n, "R_AHE", "HFE", id: "hfe\(n)"), w.pick(dataset, n, "R_AHE", "WA", id: "wa\(n)"), w.pick(dataset, n, "Hc", nil, id: "hc\(n)")]
        }
        let stored = try w.update(try w.save(w.draft(items))).evidence
        let loaded = try ThreeOmegaStandardFigureRun.load(selection: .init(datasetIDs: [dataset]), rootURL: w.e.root, service: w.e.service, extractions: true)
        let rows = ThreeOmegaExtractionTable.rows(loaded, methods: ThreeOmegaExtractionTable.Method.allCases)
        #expect(stored.count == 9 && rows.count == 9)
        for row in rows {
            let item = try #require(stored.first { $0.id == "\(row.method.rawValue)\(row.harmonic)" })
            #expect(item.value != nil && item.value == row.value && item.unit == row.method.unit, "\(row)")
            #expect(item.device == "30deg" && item.temperatureK == row.temperatureK && abs((item.temperatureK ?? 0) - 30) < 0.02)
            #expect(T().close(item.currentRmsA, 2e-3) && T().close(item.frequencyHz, 317.3) && item.datasets == [.init(id: dataset, revision: 1)])
            #expect(item.computed == .init(signal: ["1ω X", "2ω Y", "3ω X"][row.harmonic - 1], algorithm: ThreeOmegaAlgorithm.version))
        }
        #expect(stored.first { $0.id == "hfe3" }?.value != stored.first { $0.id == "wa3" }?.value)
    }

    @Test("The contract example by hand: 30°, 30 K, 2 mA, 3ω HFE is 2 mΩ; 1ω 3 Ω, 2ω 1 mΩ, Hc 0.2 T")
    func handComputed() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        let stored = try w.update(try w.save(w.draft([
            w.pick(dataset, 3, id: "a"), w.pick(dataset, 1, id: "b"), w.pick(dataset, 2, id: "c"), w.pick(dataset, 3, "Hc", nil, id: "d"),
        ]))).evidence
        for (item, expected) in zip(stored, [2e-3, 3, 1e-3]) { #expect(T().close(item.value, expected), "\(item)") }
        // The loop switches between −0.2 T and −0.3 T (0.1 T steps).
        #expect(abs((stored[3].value ?? 0) - 0.25) <= 0.051 && stored[3].unit == "T")
    }

    @Test("R_AHE(1ω) of a file with the instrument's Hall resistance says so; Hc(1ω) still reads the voltage")
    func instrumentHall() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try R.dataset(w.e, lvm: R.lvm(T.fields), conditions: R.conditions()).identity.datasetID
        let stored = try w.update(try w.save(w.draft([w.pick(dataset, 1, id: "a"), w.pick(dataset, 1, "Hc", nil, id: "b"), w.pick(dataset, 3, id: "c")]))).evidence
        #expect(stored.map(\.computed?.signal) == ["1ω Rxy (instrument)", "1ω X", "3ω X"])
    }

    // MARK: What the draft says is checked

    @Test("Each stated field that is wrong is refused with both values, and nothing is written")
    func wrongFieldsAreRefused() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        func wrong(_ change: (inout ResearchEvidence) -> Void) -> ResearchEvidence {
            var item = w.pick(dataset)
            change(&item)
            return item
        }
        try w.expectRefused(wrong { $0.device = "0deg" }, saying: "the device is 0deg", "30deg")
        try w.expectRefused(wrong { $0.temperatureK = 300 }, saying: "the temperature is 300 K", " K in SpinLab")
        try w.expectRefused(wrong { $0.currentRmsA = 0.02 }, saying: "the current is 0.02 A", "0.002")
        try w.expectRefused(wrong { $0.frequencyHz = 330 }, saying: "the frequency is 330 Hz", "317.3")
        try w.expectRefused(wrong { $0.value = 0.002; $0.unit = "mΩ" }, saying: "the unit of R_AHE(3ω) by HFE is mΩ", "Ω in SpinLab")
        try w.expectRefused(wrong { $0.value = 0.0021; $0.unit = "Ω" }, saying: "0.0021 Ω", "0.002")
        try w.expectRefused(wrong { $0.datasets[0].revision = 9 }, saying: "at revision 1, not 9")
        try w.expectRefused(wrong { $0.quantity = "Hc"; $0.method = nil; $0.value = 250; $0.unit = "mT" }, saying: "the unit of Hc(3ω) is mT", "T in SpinLab")
        // Everything that is wrong is listed at once, with the other problems of the draft.
        var draft = w.draft([wrong { $0.device = "0deg"; $0.temperatureK = 300 }])
        draft.summary = ""
        let all = try w.save(draft)
        #expect(all.state == "refused" && all.problems.count == 3, "\(all.problems)")
    }

    @Test("Rounded conditions pass, and what is stored is SpinLab's")
    func roundedConditionsPass() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        var item = w.pick(dataset)
        (item.device, item.temperatureK, item.currentRmsA, item.frequencyHz) = ("30°", 30.1, 0.00201, 317)
        let stored = try w.update(try w.save(w.draft([item]))).evidence[0]
        let plain = try #require(try E.Filling().outcomes(for: [w.pick(dataset)], rootURL: w.e.root, assets: w.e.service).first)
        #expect(plain == .filled(stored))
        #expect(stored.device == "30deg" && stored.currentRmsA != 0.00201 && stored.frequencyHz != 317)
    }

    // MARK: Refused

    @Test("A 3ω number that cannot be given is refused with the reason, and the window average never stands in")
    func ruleTwo() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        try w.expectRefused(w.pick(dataset, nil), saying: "the harmonic is missing")
        try w.expectRefused(w.pick(dataset, 3, "R_AHE", nil), saying: "R_AHE needs its method", "HFE", "WA")
        try w.expectRefused(w.pick(dataset, 3, "R_AHE", "peak to peak"), saying: "\"peak to peak\" is not one SpinLab computes")
        try w.expectRefused(w.pick(dataset, 3, "Hc", "HFE"), saying: "leave method out")
        for name in ["RAHE", "R_ahe", "AHE", "R_AHE(3ω)", "anomalous Hall resistance"] { try w.expectRefused(w.pick(dataset, 3, name), saying: "\"\(name)\" is written R_AHE") }
        for name in ["HC", "H_c", "coercive field", "μ₀Hc"] { try w.expectRefused(w.pick(dataset, 3, name, nil), saying: "\"\(name)\" is written Hc") }
        try w.expectRefused(w.pick(dataset, 5), saying: "no 5ω signal")

        let only3 = try w.add("60deg", T.csv(harmonics: ["3", "3", "3"], instruments: ["10"]))
        try w.expectRefused(w.pick(only3, 2), saying: "no 2ω Y signal")
        try w.expectRefused(w.pick(only3, 1), saying: "no 1ω signal")
        let twice = try w.add("90deg", T.csv(harmonics: ["1", "3", "3"]))
        try w.expectRefused(w.pick(twice, 3), saying: "two lock-ins record 3ω")

        // Still open near the largest field: no HFE, although the window average exists.
        let open = try w.add("120deg", T.csv(hcOe: 9500))
        let loaded = try ThreeOmegaStandardFigureRun.load(selection: .init(datasetIDs: [open]), rootURL: w.e.root, service: w.e.service, extractions: true)
        let extraction = try #require(loaded.reads.first?.outcome(3).sweep?.extraction)
        let wa = try #require(extraction.raheWAOhm)
        #expect(extraction.raheHFEOhm == nil)
        let refused = try w.save(w.draft([w.pick(open)]))
        #expect(refused.state == "refused" && refused.problems.contains { $0.contains("R_AHE(3ω) by HFE does not exist") && $0.contains(extraction.outcomes.hfe.reason ?? "?") })
        #expect(!refused.problems.joined().contains("\(wa)"))
        #expect(try w.update(try w.save(w.draft([w.pick(open, 3, "R_AHE", "WA")]))).evidence[0].value == wa)
    }

    @Test("A channel nobody confirmed and a Dataset that cannot be read are refused, not stored as unverified")
    func unconfirmedAndUnreadable() throws {
        let w = try World.make(); defer { w.cleanup() }
        typealias Read = ThreeOmegaStandardFigureSet.DatasetRead
        func answer(_ read: Read?, harmonic: Int? = 3) -> ResearchEvidenceOutcome { E.Filling.outcome(w.pick("d", harmonic), read: read) }
        func refused(_ read: Read?, _ text: String, harmonic: Int? = 3) {
            guard case let .refused(why) = answer(read, harmonic: harmonic) else { Issue.record("\(answer(read, harmonic: harmonic))"); return }
            #expect(why.joined().contains(text), "\(why)")
        }
        var waiting = Read(datasetID: "d", sampleUID: "s", device: nil, temperatureK: nil)
        waiting.unconfirmedHarmonics = [2, 3]
        waiting.declaredHarmonics = [1]
        refused(waiting, "not confirmed for this Sample")
        refused(waiting, "not confirmed for this Sample", harmonic: 1)
        waiting.declaredHarmonics = [1, 2]
        waiting.unconfirmedHarmonics = [3]
        refused(waiting, "not confirmed for this Sample")
        var broken = Read(datasetID: "d", sampleUID: "s", device: nil, temperatureK: nil)
        broken.failure = "the file is damaged"
        refused(broken, "the file is damaged")
        broken.isOtherMeasurement = true
        #expect(answer(broken) == .notComputable)
        #expect(answer(nil) == .notComputable)

        // The reader names the channels that wait.
        let resolved = try R.dataset(w.e, csv: T.csv(), conditions: R.conditions())
        #expect(ThreeOmegaStandardReader.unconfirmedHarmonics(resolved).isEmpty)
        #expect(ThreeOmegaStandardReader.unconfirmedHarmonics(try DatasetAnalysisOptionsTests().changed(resolved, channels: [])) == [2, 3])
    }

    // MARK: Not computed by SpinLab

    @Test("What SpinLab cannot compute is stored as entered and marked everywhere; without a revision it is refused")
    func notComputable() throws {
        let w = try World.make(); defer { w.cleanup() }
        let full = try w.add(), other = try w.add("0deg")
        let only1 = try w.add("60deg", T.csv(harmonics: ["1", "1", "1"], instruments: ["8"]))
        var one = w.pick(only1, 1, id: "only1w"), several = w.pick(full, id: "several"), alpha = w.pick(full, 3, "alpha", "slope", id: "alpha")
        several.datasets.append(.init(id: other, revision: nil))
        (one.value, several.value, alpha.value) = (3, 0.0021, 7)
        for item in [one, several, alpha] { try w.expectRefused(item, saying: "has no revision") }
        func revised(_ item: ResearchEvidence) -> ResearchEvidence {
            var item = item
            for index in item.datasets.indices { item.datasets[index].revision = 1 }
            return item
        }
        let note = w.pick(full, 3, nil, nil, id: "note")
        let items = [one, several, alpha, note].map(revised)
        let update = try w.update(try w.save(w.draft(items)))
        #expect(update.evidence == items)
        #expect(update.evidence.map(\.numberSource) == Array(repeating: "Entered by the agent, not verified", count: 3) + [nil])
        let preview = PublishHeldUpdatePreview.sections(of: update).flatMap(\.lines).joined(separator: "\n")
        #expect(preview.components(separatedBy: "Entered by the agent, not verified").count == 4, "\(preview)")
        // A harmonic that a 1ω-only file does not hold is a wrong selection, not an uncomputable number.
        try w.expectRefused(w.pick(only1, 3), saying: "no 3ω signal")
        // Another kind of measurement altogether.
        let afm = try ResearchTopicFixture.make(samples: 2); defer { afm.cleanup() }
        #expect(try E.Filling().outcomes(for: [afm.evidence(1, value: 0.002)], rootURL: afm.root, assets: afm.scenario.service) == [.notComputable])
    }

    @Test("A draft that says SpinLab computed its number is refused, whatever the item is")
    func claimedComputationIsRefused() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        for quantity in ["R_AHE", "alpha"] {
            var item = w.pick(dataset, 3, quantity)
            item.datasets[0].revision = 1
            item.computed = .init(signal: "3ω X", algorithm: 1)
            try w.expectRefused(item, saying: "carries `computed`")
        }
        // The field is read from the JSON, so it cannot slip through unseen.
        let text = #"{"id":"e","sampleUID":"s","datasets":[{"id":"d"}],"computed":{"signal":"x","algorithm":1}}"#
        #expect(try JSONDecoder().decode(ResearchEvidence.self, from: Data(text.utf8)).computed?.algorithm == 1)
    }

    // MARK: Nothing twice, nothing old under new numbers

    @Test("The same draft again, with or without its numbers, stores nothing twice")
    func nothingTwice() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        let first = try w.save(w.draft([w.pick(dataset)]))
        let stored = try w.update(first)
        #expect(stored.contentDigest.count == 64)
        #expect(try w.save(w.draft([w.pick(dataset)])).updateID == first.updateID)
        var typed = w.pick(dataset)
        (typed.device, typed.temperatureK, typed.value, typed.unit) = ("30deg", 30, stored.evidence[0].value, "Ω")
        let again = try w.save(w.draft([typed], topic: first.topicID))
        #expect(again.state == "alreadyStored" && again.updateID == first.updateID, "\(again)")
        // An upgrade that gives the same numbers up to rounding of the last digit.
        try w.tamper(first) {
            $0.evidence[0].value = $0.evidence[0].value.map { $0 * (1 + 1e-13) }
            $0.contentDigest = String(repeating: "0", count: 64)
        }
        let upgraded = try w.save(w.draft([w.pick(dataset)], topic: first.topicID))
        #expect(upgraded.state == "alreadyStored", "\(upgraded)")
        // Other words are another update.
        #expect(try w.save(w.draft([w.pick(dataset)], topic: first.topicID, summary: "Read twice.")).state == "saved")
        #expect(try w.count(try #require(first.topicID)) == 2)
    }

    @Test("The original draft of an update from before SpinLab filled the numbers is that update, two currents at one temperature included")
    func oldDraftIsFound() throws {
        let w = try World.make(); defer { w.cleanup() }
        let low = try w.add("30deg", T.csv(current: 2)), high = try w.add("30deg", T.csv(current: 5))
        func item(_ dataset: String, _ id: String, current: Double, value: Double) -> ResearchEvidence {
            var item = w.pick(dataset, id: id)
            (item.device, item.temperatureK, item.currentRmsA, item.value, item.unit) = ("30deg", 30, current, value, "Ω")
            item.datasets[0].revision = 1
            return item
        }
        // The second number is one SpinLab would refuse today (the loop voltages are the same, so R is 0.8 mΩ at 5 mA).
        let draft = w.draft([item(low, "e1", current: 0.002, value: 0.002), item(high, "e2", current: 0.005, value: 0.002)])
        let old = try w.save(draft, filling: ResearchEvidenceStandIn())
        #expect(old.state == "saved")
        #expect(try w.save(draft).updateID == old.updateID)
        var next = draft
        next.topic = .init(id: old.topicID)
        #expect(try w.save(next).state == "alreadyStored")
        #expect(try w.count(try #require(old.topicID)) == 1)
        // An invalid draft gets no such answer.
        next.title = ""
        #expect(try w.save(next).state == "refused")
    }

    @Test("The same words over numbers that moved on are refused with the old and the new value")
    func staleJudgementIsRefused() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        let first = try w.save(w.draft([w.pick(dataset)]))
        try w.tamper(first) {
            $0.evidence[0].value = 0.0025
            $0.evidence[0].datasets[0].revision = 0
            $0.contentDigest = String(repeating: "0", count: 64)
        }
        let before = try T().snapshot(w.e.root)
        let result = try w.save(w.draft([w.pick(dataset)], topic: first.topicID))
        #expect(result.state == "refused")
        let text = result.problems.joined(separator: "\n")
        #expect(text.contains("0.0025 Ω") && text.contains("0.002") && text.contains("revision of Dataset \(dataset) was 0, is 1 now"), "\(text)")
        #expect(try T().snapshot(w.e.root) == before)
        // Rewritten for the new numbers it is a new update.
        #expect(try w.save(w.draft([w.pick(dataset)], topic: first.topicID, summary: "The value is lower than first reported.")).state == "saved")
    }

    @Test("A draft that states every number is computed again too: other numbers now are refused, never answered as stored")
    func fullyStatedDraftIsComputedAgain() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        // Older code that gave 2.5 mΩ filled the first update; the draft repeats exactly what it stored.
        let older = ResearchEvidenceStandIn { item in
            guard case let .filled(now)? = try? E.Filling().outcomes(for: [item], rootURL: w.e.root, assets: w.e.service).first else { return .notComputable }
            var item = now
            item.value = 0.0025
            return .filled(item)
        }
        let first = try w.save(w.draft([w.pick(dataset)]), filling: older)
        var stated = try w.update(first).evidence[0]
        #expect(stated.computed != nil && stated.value == 0.0025)
        stated.computed = nil
        let draft = w.draft([stated], topic: first.topicID)
        #expect(try w.save(draft, filling: older).updateID == first.updateID, "the same code again: the same update")
        let before = try T().snapshot(w.e.root)
        let now = try w.save(draft)
        #expect(now.state == "refused" && now.problems.joined().contains("0.0025") && now.problems.joined().contains("and 0.002"), "\(now)")
        // With the numbers left out as well, whether or not the stored update is the latest one.
        #expect(try w.save(w.draft([w.pick(dataset)], topic: first.topicID)).state == "refused")
        #expect(try T().snapshot(w.e.root) == before)
    }

    // MARK: The open app

    @Test("Saved by the command or by the open app, the update is the same; a request of another version is left alone and the command gets no answer")
    func openAppGivesTheSame() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        let requests = w.scratch.appending(path: "queue", directoryHint: .isDirectory)
        var other = w.draft([w.pick(dataset)])
        other.topic.question = "Which numbers does the open app give?"
        let direct = try w.update(try w.save(w.draft([w.pick(dataset)])))

        final class Box: @unchecked Sendable { var value: ResearchSaveResult? }
        func throughApp(_ draft: ResearchDraft, timeout: TimeInterval, app: () -> Bool) -> ResearchSaveResult? {
            let box = Box(), done = DispatchSemaphore(value: 0)
            let root = w.e.root
            Thread {
                box.value = try? ResearchTopicSaveQueue.submitAndWait(
                    draft: draft, figuresFolder: nil, libraryRoot: root, requestsDirectory: requests, timeout: timeout, processingLimit: 30, pollInterval: 0.02
                )
                done.signal()
            }.start()
            for _ in 0..<200 where !app() { Thread.sleep(forTimeInterval: 0.02) }
            #expect(done.wait(timeout: .now() + 30) == .success)
            return box.value
        }
        let answered = try #require(throughApp(other, timeout: 10) {
            ResearchTopicSaveQueue.processNext(requestsDirectory: requests, lease: w.lease, assets: w.e.service, filling: E.Filling())
        })
        #expect(answered.writer == "app")
        #expect(try w.update(answered).evidence == direct.evidence)

        // An app of another version: it knows only its own schema, so the request stays until the command withdraws it.
        #expect(ResearchSaveRequest.schemaVersion.hasSuffix("/v2"))
        var foreign = other
        foreign.topic.question = "Who picks this up?"
        let before = try T().snapshot(w.e.root)
        let ignored = throughApp(foreign, timeout: 1) {
            guard let name = (try? FileManager.default.contentsOfDirectory(atPath: requests.path))?.first(where: { $0.hasPrefix("pending-") }) else { return false }
            let url = requests.appending(path: name).appending(path: "request.json")
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            try? Data(text.replacingOccurrences(of: "research-save-request/v2", with: "research-save-request/v3").utf8).write(to: url)
            #expect(!ResearchTopicSaveQueue.processNext(requestsDirectory: requests, lease: w.lease, assets: w.e.service, filling: E.Filling()))
            return true
        }
        #expect(ignored?.state == "noAnswer" && ignored?.problems.first?.contains("quit it") == true)
        #expect(try T().snapshot(w.e.root) == before)
    }

    // MARK: Recompute

    @Test("Right after a save every number, unit and condition is unchanged")
    func recomputeAfterSave() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add("30deg", T.csv(noise: 0.05))
        let saved = try w.save(w.draft([w.pick(dataset, id: "a"), w.pick(dataset, 2, "R_AHE", "WA", id: "b"), w.pick(dataset, 1, "Hc", nil, id: "c")]))
        let report = try w.recompute(saved)
        #expect(report.state == "unchanged" && report.checked.evidence == 3, "\(report)")
    }

    @Test("A wrong unit or condition of an old update is named, and is no change of the computation; rounded ones are no alarm")
    func recomputeNamesWhatDisagrees() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add(), twin = try w.add("30deg", T.csv(salt: 1, scale: 1.05))
        func old(_ change: (inout ResearchEvidence) -> Void) throws -> X.Report {
            var item = w.pick(dataset)
            (item.device, item.temperatureK, item.currentRmsA, item.frequencyHz, item.value, item.unit) = ("30°", 30, 0.002, 317, 0.002, "Ω")
            item.datasets[0].revision = 1
            change(&item)
            var second = w.pick(twin, id: "e2")
            second.quantity = nil
            second.datasets[0].revision = 1
            var draft = w.draft([item, second])
            draft.topic.question = "Old numbers \(UUID().uuidString)"
            return try w.recompute(try w.save(draft, filling: ResearchEvidenceStandIn()))
        }
        #expect(try old { _ in }.state == "unchanged")
        // 2 mΩ is 0.002 Ω; 0.002 mΩ is not.
        #expect(try old { $0.value = 2; $0.unit = "mΩ" }.state == "unchanged")
        for (change, item) in [
            ({ $0.unit = "mΩ" }, "unit"), ({ $0.unit = "T" }, "unit"), ({ $0.device = "0deg" }, "device"), ({ $0.temperatureK = 300 }, "temperature"),
            ({ $0.currentRmsA = 0.02 }, "current"), ({ $0.frequencyHz = 17 }, "frequency"),
        ] as [((inout ResearchEvidence) -> Void, String)] {
            let report = try old(change)
            #expect(report.state == "mismatched" && report.changes.isEmpty && report.mismatches.map(\.item) == [item], "\(item): \(report)")
        }
        // Hc is checked in tesla.
        let hc = try #require(try w.update(try w.save(w.draft([w.pick(dataset, 3, "Hc", nil)]))).evidence[0].value)
        #expect(try old { $0.quantity = "Hc"; $0.method = nil; $0.value = hc * 1e4; $0.unit = "Oe" }.state == "unchanged")
        #expect(try old { $0.quantity = "Hc"; $0.method = nil; $0.value = hc; $0.unit = "Oe" }.mismatches.map(\.item) == ["unit"])
        // The number of a repeat under the wrong Dataset, and one without a unit.
        let swapped = try old { $0.value = 0.0021 }
        #expect(swapped.state == "changed" && swapped.changes.first?.note?.contains(twin) == true, "\(swapped.changes)")
        let bare = try old { $0.unit = nil }
        #expect(bare.state == "partial" && bare.notCompared.contains { $0.contains("no unit is recorded") }, "\(bare)")
    }

    @Test("A stored update without a Dataset revision is damaged; one saved before the marks existed opens as before")
    func storedUpdates() throws {
        let w = try World.make(); defer { w.cleanup() }
        let dataset = try w.add()
        let saved = try w.save(w.draft([w.pick(dataset)]))
        try w.tamper(saved) { $0.evidence[0].computed = nil }
        let topicID = try #require(saved.topicID)
        let shown = try #require(try w.service.show(topicID: topicID)).updates[0]
        #expect(shown.evidence[0].numberSource == "Entered by the agent, not verified")
        try w.tamper(saved) { $0.evidence[0].datasets[0].revision = nil }
        #expect(throws: ResearchStoreError.self) { try w.service.show(topicID: topicID) }
    }
}
