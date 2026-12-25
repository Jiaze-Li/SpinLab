import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #681: `analyze recompute` recomputes a saved research update from the Datasets it recorded and lists every number
/// that changed. Synthetic data only (the hand computation of `ThreeOmegaReadOnlyAnalysisTests`: 3ω R_AHE 2 mΩ).
@Suite("Research update recompute", .rulesGlobalState)
struct ResearchRecomputeTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests
    typealias X = ThreeOmegaResearchRecompute

    struct Saved {
        let e: P2a.Env
        let scratch: URL
        let topicID: String
        let updateID: String
        let reference: String
        let device: String
        var updateURL: URL { e.root.appending(path: "records/research/\(topicID)/updates/\(updateID)/update.json") }
        func cleanup() {
            try? FileManager.default.removeItem(at: scratch)
            R.P.cleanup(e)
        }
    }

    /// A topic with one update: the standard figure set of one Sample (0° and 30°), evidence e1 (30°, 3ω R_AHE as given)
    /// and e2 (0°, 3ω R_AHE 2 mΩ, correct). The numbers are stored as entered, as in every update from before SpinLab filled them.
    /// `views` and `deviceCSV` make other updates of the same form: which loop views were stored, and the 30° loop.
    static func saved(
        recordedValue: Double = 0.002, method: String = "HFE", views: [ThreeOmegaStandardFigureSet.View] = ThreeOmegaStandardFigureSet.View.allCases,
        versusTemperature: Bool = true, deviceCSV: Data = T.csv()
    ) throws -> Saved {
        let base = T()
        let e = try R.env()
        let a = try base.add(e, device: "0deg", csv: T.csv())
        let b = try base.add(e, device: "30deg", csv: deviceCSV)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "SpinLab_recompute_\(UUID().uuidString)", directoryHint: .isDirectory)
        let figures = scratch.appending(path: "figures", directoryHint: .isDirectory)
        _ = try ThreeOmegaStandardFigureRun.run(selection: .init(sampleUIDs: [e.s.uidA]), request: .init(views: views, versusTemperature: versusTemperature),
                                                rootURL: e.root, service: e.service, outputFolder: figures)
        _ = try ResearchSubmitCommand.sealedFigureSet(in: figures, parameters: ["views": "test"], keyURL: ResearchFigureSeal.defaultKeyURL())
        func evidence(_ id: String, device: String, dataset: String, value: Double, method: String) -> ResearchEvidence {
            .init(id: id, sampleUID: e.s.uidA, sample: nil, device: device, harmonic: 3, temperatureK: 30, currentRmsA: 0.002, frequencyHz: nil,
                  datasets: [.init(id: dataset, revision: 1)], quantity: "R_AHE", method: method, value: value, unit: "Ω")
        }
        let draft = ResearchDraft(
            topic: .init(id: nil, title: "Recompute example", question: "Does the 30° device give 2 mΩ?"),
            kind: .newMeasurement, title: "First look", summary: "Both devices read.", author: .init(kind: "agent", name: "recompute-test"),
            claims: [.init(id: "c1", text: "Both devices give a 3ω R_AHE.", state: .supported, change: .new, evidence: ["e1", "e2"])],
            synthesis: .init(known: [.init(updateID: nil, claimID: "c1")]),
            evidence: [evidence("e1", device: "30deg", dataset: b.dataset, value: recordedValue, method: method), evidence("e2", device: "0deg", dataset: a.dataset, value: 0.002, method: "HFE")]
        )
        let lease = LibraryWriteLease(lockDirectory: scratch.appending(path: "lease", directoryHint: .isDirectory))
        #expect(lease.acquire(rootURL: e.root) == .writable)
        defer { lease.release() }
        let result = try ResearchTopicService(rootURL: e.root, assets: e.service, lease: lease).save(draft: draft, figuresFolder: figures, filling: ResearchEvidenceStandIn())
        #expect(result.state == "saved", "\(result.problems)")
        return Saved(e: e, scratch: scratch, topicID: try #require(result.topicID), updateID: try #require(result.updateID), reference: a.dataset, device: b.dataset)
    }

    /// Rewrites the stored update in place: only to stand in for a Dataset that moved on or is gone, which these
    /// synthetic mapped Datasets cannot do through the Library.
    static func tamper(_ s: Saved, _ change: (inout ResearchUpdate) -> Void) throws {
        var update = try JSONDecoder().decode(ResearchUpdate.self, from: Data(contentsOf: s.updateURL))
        change(&update)
        try ResearchTopicStore.makeEncoder().encode(update).write(to: s.updateURL, options: .atomic)
    }

    @Test("Unchanged data and code: every number compared is the same, and nothing in the Library is written")
    func unchanged() throws {
        let s = try Self.saved(); defer { s.cleanup() }
        let before = try T().snapshot(s.e.root)
        let report = try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        #expect(report.state == "unchanged", "\(report.changes) \(report.notCompared)")
        #expect(report.updateID == s.updateID && report.datasets.allSatisfy { $0.state == "current" } && report.datasets.count == 2)
        #expect(report.checked.evidence == 2 && report.checked.figures > 0 && report.checked.sweeps > 0 && report.checked.curves > 0 && report.checked.coverageRows > 0)
        #expect(try T().snapshot(s.e.root) == before)
    }

    @Test("A recorded number that today's code does not give is listed, on the same revision")
    func changedOnSameRevision() throws {
        let s = try Self.saved(recordedValue: 0.0021); defer { s.cleanup() }
        let report = try X.run(topicID: s.topicID, updateID: s.updateID, rootURL: s.e.root, service: s.e.service)
        #expect(report.state == "changed")
        let change = try #require(report.changes.first { $0.location == "evidence e1" })
        #expect(change.basis == "sameRevision" && change.datasetID == s.device && change.quantity == "R_AHE(3ω)")
        #expect(change.recorded == 0.0021 && change.recomputed.map { abs($0 - 0.002) < 1e-12 } == true)
        #expect(abs((change.relativeDifference ?? 0) - 0.0001 / 0.0021) < 1e-9)
        #expect(!report.changes.contains { $0.location == "evidence e2" })
    }

    @Test("Changed curve values of a stored figure are listed with the figure and the size of the change")
    func changedFigure() throws {
        let s = try Self.saved(); defer { s.cleanup() }
        let update = try JSONDecoder().decode(ResearchUpdate.self, from: Data(contentsOf: s.updateURL))
        let figure = try #require(update.figures.first { $0.kind == .loopOverlay && $0.view == .fit && $0.devices?.contains("30deg") == true && $0.harmonic == 3 })
        let dataURL = s.updateURL.deletingLastPathComponent().appending(path: figure.data)
        var data = try JSONDecoder().decode(ThreeOmegaStandardFigureContract.FigureData.self, from: Data(contentsOf: dataURL))
        let scale = max(data.curves[0].y.map(abs).max() ?? 0, 1e-6)
        data.curves[0].y[0] += 0.5 * scale
        data.sweeps[0].raheHFEOhm = (data.sweeps[0].raheHFEOhm ?? 0.001) * 2
        try ResearchTopicStore.makeEncoder().encode(data).write(to: dataURL)
        let report = try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        #expect(report.state == "changed")
        #expect(report.changes.contains { $0.location == "figure \(figure.id) curve \(data.curves[0].label)" && $0.quantity == "curve values" && ($0.relativeDifference ?? 0) > 0.01 })
        #expect(report.changes.contains { $0.location == "figure \(figure.id) sweep \(data.sweeps[0].datasetID)" && $0.quantity == "R_AHE (HFE)" && $0.basis == "sameRevision" })
    }

    @Test("A Dataset that moved on is recomputed from its current revision and marked; one that is gone is listed, not guessed")
    func revisedAndMissing() throws {
        let s = try Self.saved(recordedValue: 0.0021); defer { s.cleanup() }
        try Self.tamper(s) { update in
            // e1 was recorded at revision 0 of the 30° Dataset (it is at 1 now); e2 names a Dataset that is gone.
            update.evidence[0].datasets = [.init(id: s.device, revision: 0)]
            update.evidence[1].datasets = [.init(id: "dst_gone", revision: 1)]
        }
        let report = try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        let states = Dictionary(uniqueKeysWithValues: report.datasets.map { ($0.id, $0) })
        #expect(states[s.device]?.state == "revised" && states[s.device]?.recordedRevision == 0 && states[s.device]?.currentRevision == 1)
        #expect(states["dst_gone"]?.state == "missing" && states["dst_gone"]?.currentRevision == nil)
        #expect(report.changes.first { $0.location == "evidence e1" }?.basis == "revisedDataset")
        #expect(!report.changes.contains { $0.location == "evidence e2" })
        #expect(report.notCompared.contains { $0.contains("dst_gone") && $0.hasPrefix("Dataset") })
        #expect(report.notCompared.contains { $0 == "Evidence e2: not compared, its Dataset dst_gone is gone." })
        #expect(report.state == "changed")
    }

    @Test("A gone Dataset alone makes the report partial, never unchanged")
    func missingAloneIsPartial() throws {
        let s = try Self.saved(); defer { s.cleanup() }
        try Self.tamper(s) { update in update.evidence[1].datasets = [.init(id: "dst_gone", revision: 1)] }
        let report = try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        #expect(report.state == "partial" && report.changes.isEmpty, "\(report.changes)")
        #expect(report.notCompared.contains { $0 == "Evidence e2: not compared, its Dataset dst_gone is gone." })
    }

    @Test("Evidence SpinLab cannot recompute is listed under notCompared with the reason")
    func notRecomputable() throws {
        let s = try Self.saved(); defer { s.cleanup() }
        try Self.tamper(s) { update in
            update.evidence[0].quantity = "alpha"
            update.evidence[1].datasets.append(.init(id: s.device, revision: 1))
        }
        let report = try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        #expect(report.state == "partial", "\(report.changes)")
        #expect(report.notCompared.contains { $0.contains("Evidence e1") && $0.contains("alpha") })
        #expect(report.notCompared.contains { $0.contains("Evidence e2") && $0.contains("combines 2 Datasets") })
    }

    /// Too few high-field points for an HFE; the window average of the 3ω loop still exists.
    static let noHFE = T.csv(fields: [10000, 5000, 0, -5000, -10000, -5000, 0, 5000, 10000])

    /// What `analyze extract` gives for the 30° loop at 3ω.
    static func extracted(_ s: Saved) throws -> ThreeOmegaStandardFigureSet.Extraction {
        let loaded = try ThreeOmegaStandardFigureRun.load(selection: .init(datasetIDs: [s.device]), rootURL: s.e.root, service: s.e.service, extractions: true)
        return try #require(loaded.reads.first?.outcome(3).sweep?.extraction)
    }

    @Test("An update without the fit view, one loop without HFE: unchanged, also with R_AHE(T) stored, and the other loop's HFE evidence is compared", arguments: [false, true])
    func processedOnlyHasNoFitFailure(versusTemperature: Bool) throws {
        let s = try Self.saved(views: [.processed], versusTemperature: versusTemperature, deviceCSV: Self.noHFE); defer { s.cleanup() }
        let extraction = try Self.extracted(s)
        #expect(extraction.raheHFEOhm == nil)
        let wa = try #require(extraction.raheWAOhm)
        try Self.tamper(s) { update in
            update.evidence[0].method = "WA"
            update.evidence[0].value = wa
        }
        let update = try JSONDecoder().decode(ResearchUpdate.self, from: Data(contentsOf: s.updateURL))
        #expect(update.coverage.contains { $0.harmonic == 3 && $0.state == .drawn }, "the loops must be drawn together: \(update.coverage)")
        #expect(X.storedViews(update) == [.processed] && update.figures.contains { $0.kind == .raheVsT && $0.view == .fit } == versusTemperature)
        let report = try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        #expect(report.state == "unchanged", "\(report.changes) \(report.notCompared)")
        #expect(report.checked.evidence == 2 && report.checked.coverageRows == update.coverage.count && report.checked.coverageRows > 0)
    }

    @Test("An update with the fit view still reports a real fitFailure change; one whose fit failed when saved is unchanged")
    func fitFailureIsStillCompared() throws {
        let s = try Self.saved(views: [.processed, .fit], versusTemperature: false, deviceCSV: Self.noHFE); defer { s.cleanup() }
        try Self.tamper(s) { $0.evidence.removeFirst() }
        let stored = try JSONDecoder().decode(ResearchUpdate.self, from: Data(contentsOf: s.updateURL))
        // The fit view was asked for and drawn for no harmonic: only the coverage says so.
        #expect(stored.figures.allSatisfy { $0.view == .processed } && stored.coverage.contains { $0.state == .fitFailure && $0.harmonic == 3 })
        let same = try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        #expect(same.state == "unchanged", "\(same.changes) \(same.notCompared)")

        // The 3ω row was drawn with its fit when saved (a fit figure and `drawn`), and has no HFE now.
        var fit = try #require(stored.figures.first { $0.harmonic == 3 })
        fit.id = "fig_fit"
        fit.view = .fit
        try Self.tamper(s) { update in
            update.figures.append(fit)
            for index in update.coverage.indices { update.coverage[index].state = .drawn }
        }
        let report = try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        #expect(report.state == "changed")
        #expect(report.changes.contains { $0.location.hasPrefix("coverage") && $0.location.contains("3ω") && $0.recordedText == "drawn" && $0.recomputedText == "fitFailure" })
    }

    @Test("Window-average evidence is compared with the window average, never with HFE", arguments: ["WA", "window average", "Window average"])
    func windowAverageEvidence(method: String) throws {
        // A rippled loop: its HFE and window average differ.
        let s = try Self.saved(method: method, deviceCSV: T.csv(noise: 0.05)); defer { s.cleanup() }
        let extraction = try Self.extracted(s)
        let wa = try #require(extraction.raheWAOhm), hfe = try #require(extraction.raheHFEOhm)
        #expect(X.difference(recorded: wa, recomputed: hfe) != nil, "the test needs two different numbers")
        func run(_ value: Double, method: String = method) throws -> X.Report {
            try Self.tamper(s) { update in
                update.evidence[0].value = value
                update.evidence[0].method = method
            }
            return try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        }
        let same = try run(wa)
        #expect(same.state == "unchanged" && same.checked.evidence == 2, "\(same.changes) \(same.notCompared)")
        let change = try #require(try run(hfe).changes.first)
        #expect(change.location == "evidence e1" && change.quantity == "R_AHE(3ω) (window average)" && change.recorded == hfe && change.recomputed == wa)
        #expect(try run(wa, method: "HFE").changes.first?.recomputed == hfe)
    }

    @Test("Another method, and Hc by window average, stay under notCompared")
    func otherMethodsAreNotCompared() throws {
        let s = try Self.saved(); defer { s.cleanup() }
        try Self.tamper(s) { update in
            update.evidence[0].method = "peak to peak"
            update.evidence[1].quantity = "Hc"
            update.evidence[1].method = "WA"
        }
        let report = try X.run(topicID: s.topicID, updateID: nil, rootURL: s.e.root, service: s.e.service)
        #expect(report.state == "partial" && report.checked.evidence == 0, "\(report.changes)")
        #expect(report.notCompared.contains { $0.contains("Evidence e1") && $0.contains("peak to peak") })
        #expect(report.notCompared.contains { $0.contains("Evidence e2") && $0.contains("Hc by method WA") })
    }

    @Test("The command: exit 0 unchanged, 1 changed, words read strictly, --out outside the Library")
    func command() throws {
        let s = try Self.saved(recordedValue: 0.0021); defer { s.cleanup() }
        let ok = try T().cli(["recompute", "--topic", s.topicID], library: s.e.root)
        #expect(ok.exitCode == 1)
        let report = try JSONDecoder().decode(X.Report.self, from: Data((ok.output ?? "").utf8))
        #expect(report.schema == X.schemaName && report.changes.contains { $0.location == "evidence e1" })
        #expect(throws: (any Error).self) { try T().cli(["recompute"], library: s.e.root) }
        #expect(throws: (any Error).self) { try T().cli(["recompute", "--topic", "top_missing"], library: s.e.root) }
        #expect(throws: (any Error).self) { try T().cli(["recompute", "--topic", s.topicID, "--sample", "x"], library: s.e.root) }
        #expect(throws: (any Error).self) {
            try T().cli(["recompute", "--topic", s.topicID, "--out", s.e.root.appending(path: "r.json").path], library: s.e.root)
        }
        let out = s.scratch.appending(path: "recompute.json")
        let written = try T().cli(["recompute", "--topic", s.topicID, "--update", s.updateID, "--out", out.path], library: s.e.root)
        #expect(written.output == nil && written.exitCode == 1 && FileManager.default.fileExists(atPath: out.path))
    }

    @Test("An update saved in the old form (one device against the 0° device) still opens unchanged and finds its figure among the batch figures")
    func oldFormStillOpens() throws {
        let url = ResearchContractGoldenTests.goldenURL.deletingLastPathComponent().appending(path: "research-contract-v1-pair-figures.json")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let raw = try #require(root["update"] as? [String: Any])
        let update = try JSONDecoder().decode(ResearchUpdate.self, from: JSONSerialization.data(withJSONObject: raw))
        // Re-encoded, it is the stored file: the new optional fields are absent, nothing else moved.
        let again = try #require(try JSONSerialization.jsonObject(with: ResearchTopicStore.makeEncoder().encode(update)) as? [String: Any])
        #expect(NSDictionary(dictionary: again).isEqual(to: raw), "an old update changes when it is opened")
        #expect(update.figures.allSatisfy { $0.devices == nil } && update.coverage.allSatisfy { $0.devices == nil })

        let old = try #require(update.figures.first { $0.kind == .loopOverlay && $0.view == .fit && $0.harmonic == 3 && $0.device == "30deg" })
        func batch(harmonic: Int, devices: [String], datasets: [String]) -> ThreeOmegaStandardFigureContract.Figure {
            .init(
                id: "fig_new", kind: "loopOverlay", view: "fit", sampleUID: old.sampleUID ?? "", harmonic: harmonic, temperatureK: old.temperatureK,
                referenceDevice: nil, device: nil, devices: devices,
                conditions: .init(currentRmsA: old.conditions?.currentRmsA, frequencyHz: old.conditions?.frequencyHz, method: "HFE"),
                datasets: datasets.map { .init(id: $0, revision: 1) }, repeats: 1, unit: "Ω", caption: "", image: "", data: "", width: 0, height: 0, featured: false
            )
        }
        let stored = old.datasets.map(\.id)
        #expect(X.matches(batch(harmonic: 3, devices: ["0deg", "30deg", "60deg"], datasets: stored + ["dst_60deg"]), old))
        #expect(!X.matches(batch(harmonic: 2, devices: ["0deg", "30deg"], datasets: stored), old))
        #expect(!X.matches(batch(harmonic: 3, devices: ["0deg", "60deg"], datasets: stored), old), "the 30° device is not in it")
    }

    @Test("A figure drawn without extractions records no R_AHE or Hc: recomputing with them is not a change, and a report always encodes")
    func loopsOnlyFigureIsNotChangedByExtractions() throws {
        func data(view: String, rahe: Double?) -> ThreeOmegaStandardFigureContract.FigureData {
            .init(figureID: "f", kind: "loopOverlay", view: view, units: [:], curves: [], sweeps: [
                .init(datasetID: "d", revision: 1, device: "0deg", temperatureK: 30, currentRmsA: 0.002, frequencyHz: 17, raheHFEOhm: rahe, raheWAOhm: rahe, hcT: rahe, warnings: [])
            ], absent: [], notes: [])
        }
        var report = X.Report(state: "unchanged", topicID: "t", updateID: "u", recordedAppVersion: "x", datasets: [])
        X.compare(data(view: "processed", rahe: nil), data(view: "processed", rahe: 0.002), figureID: "f", basis: "b", into: &report)
        #expect(report.changes.isEmpty)
        // A fit figure that stored a number and now has none is a change, with a finite or absent difference that can be written.
        X.compare(data(view: "fit", rahe: 0.002), data(view: "fit", rahe: nil), figureID: "f", basis: "b", into: &report)
        #expect(!report.changes.isEmpty)
        _ = try JSONEncoder().encode(report)
    }
}
