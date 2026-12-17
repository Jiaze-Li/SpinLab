import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #528 phase 3: one call plots one batch's 3ω Datasets with the applied plot settings — a 1ω reference and
/// one field sweep per declared harmonic for each device, one comparison per harmonic — reads only the batch,
/// adds nothing on a second run, does not redraw a deleted Plot and writes no Sample Result. Synthetic data only.
@Suite("3ω batch plots", .rulesGlobalState)
@MainActor
struct ThreeOmegaBatchPlotRunTests {
    typealias R = P5bThreeOmegaStandardReadTests
    let base = ThreeOmegaAutoPlotTests()

    private static var steps = 40

    /// One standardized 123w Dataset of Sample A, as its Source and Dataset IDs.
    func add(_ f: ThreeOmegaAutoPlotTests.Fixture, device: String, harmonics: [String] = ["1", "2", "3"]) throws -> (source: String, dataset: String) {
        Self.steps += 1
        let resolved = try R.dataset(
            f.e, csv: R.csv(R.fieldsOe(steps: Self.steps), harmonics: harmonics, temperature: "30"),
            conditions: R.conditions(device: device, temperature: "30")
        )
        return (resolved.identity.sourceID, resolved.identity.datasetID)
    }

    func figures(_ report: ThreeOmegaBatchPlotRun.Report) -> [String] {
        report.samples.flatMap(\.figures).map { "\($0.kind)|\($0.device ?? "-")|\($0.harmonic)|\($0.state)" }.sorted()
    }

    @Test("1ω reference, 2ω and 3ω per device and a comparison per harmonic; only the batch is read; a second run adds nothing")
    func batchFigures() async throws {
        let f = try base.makeFixture(); defer { base.cleanup(f) }
        let older = try add(f, device: "0deg")
        let a = try add(f, device: "0deg")
        let b = try add(f, device: "30deg")
        let before = try base.sampleJSON(f)
        let preset = try base.applyPreset(f, enabled: false)

        let report = await ThreeOmegaBatchPlotRun.run(batch: [f.uid: [a.source, b.source]], rootURL: f.root, service: f.service)
        #expect(report.state == "done", "\(report)")
        #expect(report.preset?.presetVersionID == preset.presetVersionID && report.preset?.automaticPlotting == false)
        let sample = try #require(report.samples.first)
        #expect(sample.harmonics == [1, 2, 3])
        #expect(sample.devices == ["0deg", "30deg"])
        #expect(sample.datasetIDs == [a.dataset, b.dataset].sorted())
        #expect(figures(report) == [
            "comparisonNomega|-|2|published", "comparisonNomega|-|3|published",
            "device1omega|0deg|1|published", "device1omega|30deg|1|published",
            "deviceNomega|0deg|2|published", "deviceNomega|0deg|3|published",
            "deviceNomega|30deg|2|published", "deviceNomega|30deg|3|published",
        ], "\(report.samples.flatMap(\.figures).map { "\($0.kind) \($0.harmonic) \($0.detail ?? "")" })")
        #expect(sample.comparisons.map(\.harmonic) == [2, 3])
        #expect(sample.comparisons.allSatisfy { $0.comparableGroups == 1 })

        let stored = try base.plots(f)
        #expect(stored.count == 8)
        #expect(stored.allSatisfy { !$0.row.inputs.map(\.datasetID).contains(older.dataset) })
        let declared: Set<String> = Set(stored.compactMap { $0.stored.manifest.science.declaredInputs?["harmonic"] })
        #expect(declared.isSuperset(of: ["2", "3"]))

        let again = await ThreeOmegaBatchPlotRun.run(batch: [f.uid: [a.source, b.source]], rootURL: f.root, service: f.service)
        #expect(again.state == "done")
        #expect(again.counts.alreadyPublished == 8 && again.counts.published == 0)
        #expect(try f.service.listPlots(rootURL: f.root).count == 8)
        #expect(try base.sampleJSON(f) == before)
        // The settings were read, not changed.
        #expect(f.service.autoPlotPresets.readAutoPlotPresetFile(ThreeOmegaAutoPlotPreset.self, rootURL: f.root).effective == preset)
    }

    @Test("Without applied 3ω plot settings nothing is drawn and the report says what to do")
    func needsPreset() async throws {
        let f = try base.makeFixture(); defer { base.cleanup(f) }
        let a = try add(f, device: "0deg")
        let report = await ThreeOmegaBatchPlotRun.run(batch: [f.uid: [a.source]], rootURL: f.root, service: f.service)
        #expect(report.state == "needsPreset")
        #expect(report.detail?.contains("3ω Workbench") == true)
        #expect(try f.service.listPlots(rootURL: f.root).isEmpty)
    }

    @Test("A deleted batch Plot is not drawn again; a harmonic missing on one device is explained and the rest is drawn")
    func deletedAndMissingHarmonic() async throws {
        let f = try base.makeFixture(); defer { base.cleanup(f) }
        let a = try add(f, device: "0deg")
        let b = try add(f, device: "30deg", harmonics: ["1", "4", "3"])
        _ = try base.applyPreset(f)
        let batch = [f.uid: Set([a.source, b.source])]

        let first = await ThreeOmegaBatchPlotRun.run(batch: batch, rootURL: f.root, service: f.service)
        let missing = first.samples.flatMap(\.figures).filter { $0.state == "skipped" }
        #expect(missing.contains { $0.kind == "deviceNomega" && $0.device == "30deg" && $0.harmonic == 2 }, "\(first.samples.flatMap(\.figures))")
        #expect(missing.allSatisfy { !($0.detail ?? "").isEmpty })
        #expect(first.samples.flatMap(\.figures).contains { $0.kind == "deviceNomega" && $0.device == "30deg" && $0.harmonic == 3 && $0.state == "published" })
        #expect(first.counts.failed == 0)

        let plot = try #require(try base.plots(f).first)
        let plan = try f.service.planAssetDeletion(target: .plot(plot.row.record.id), rootURL: f.root)
        _ = try f.service.commitAssetDeletion(target: .plot(plot.row.record.id), plan: plan, operationID: "del-528", rootURL: f.root)
        let kept = try f.service.listPlots(rootURL: f.root).map(\.record)

        let second = await ThreeOmegaBatchPlotRun.run(batch: batch, rootURL: f.root, service: f.service)
        #expect(second.counts.published == 0)
        #expect(try f.service.listPlots(rootURL: f.root).map(\.record) == kept)
    }
}
