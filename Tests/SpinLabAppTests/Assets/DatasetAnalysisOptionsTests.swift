import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// #644: what a stored Dataset can be analysed for is judged from its columns, never from its workflow name. Synthetic data
/// only (the hand-computed loops of `ThreeOmegaReadOnlyAnalysisTests`: 2ω R_AHE 1 mΩ, 3ω 2 mΩ).
@Suite("Analyses a Dataset can be used for", .rulesGlobalState)
struct DatasetAnalysisOptionsTests {
    typealias T = ThreeOmegaReadOnlyAnalysisTests
    typealias A = ThreeOmegaReadOnlyAnalysis
    typealias R = P5bThreeOmegaStandardReadTests
    typealias Run = DatasetAnalysisOptionsRun
    let t = T()

    /// Gives a stored measurement another confirmed name, as an archive correction would; its Dataset stays as it is.
    func rename(_ e: P2a.Env, source: String, to name: String) throws {
        let db = try #require(try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false))
        #expect(try db.execute("UPDATE source_context SET workflow_id = ? WHERE source_id = ?;", [.text(name), .text(source)]) >= 0)
    }

    func option(_ resolved: ResolvedMeasurement, _ analysis: String) throws -> DatasetAnalysisOption {
        try #require(Run.options(of: resolved).first { $0.analysis == analysis })
    }

    /// The same measurement without the columns `dropped` says, or with other confirmed channels.
    func changed(
        _ m: ResolvedMeasurement, channels: [EffectiveChannel]? = nil, drop dropped: (MeasurementColumnSemantics) -> Bool = { _ in false }
    ) throws -> ResolvedMeasurement {
        guard case let .standardized(d) = m.table else { throw LibraryAssetError.invalidPayload("not mapped") }
        let dataset = StandardizedTableDataset(
            loaderFormat: d.loaderFormat, rowCount: d.rowCount, columns: d.columns.filter { !($0.semantics.map(dropped) ?? false) },
            diagnostics: d.diagnostics, rawMetadata: d.rawMetadata, mappingProvenance: d.mappingProvenance, effectiveContext: d.effectiveContext
        )
        return ResolvedMeasurement(
            table: .standardized(dataset), identity: m.identity, workflowID: m.workflowID, conditions: m.conditions,
            effectiveChannels: channels ?? m.effectiveChannels, isSampleTrashed: false, sourceAvailability: m.sourceAvailability
        )
    }

    @Test("A 123w file: 2ω and 3ω can be analysed; AHE and RT name what they lack, and the answer agrees with the reader")
    func lockInFieldSweep() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let m = try R.dataset(e, csv: T.csv(), conditions: R.conditions())
        let sweep = try option(m, "3ω field sweep")
        #expect(sweep.state == .available && sweep.signals == ["2ω Y", "3ω"] && sweep.missing.isEmpty && sweep.toConfirm.isEmpty)
        #expect(sweep.run.contains(m.identity.datasetID))
        let ahe = try option(m, "AHE"), rt = try option(m, "RT")
        #expect(ahe.state == .missing && ahe.missing == ["the data has no DC Hall resistance (Rxy)"])
        #expect(rt.state == .missing && rt.missing.contains("the data has no temperature sweep axis"))

        // Every need is named on its own, and two at once are both named.
        let current = try option(try changed(m) { $0.quantity == .current }, "3ω field sweep")
        #expect(current.state == .missing && current.missing.count == 1 && current.missing[0].contains("no excitation current"))
        let both = try option(try changed(m) { $0.quantity == .current || $0.quantity == .externalMagneticField }, "3ω field sweep")
        #expect(both.missing.count == 2 && both.missing[0] == ThreeOmegaStandardReader.noFieldSweep && both.signals.isEmpty)
        // 2ω X without its Y is no 2ω signal: 2ω reads Y.
        let onlyX = try option(try changed(m) { $0.harmonic == .order(2) && $0.component == .y }, "3ω field sweep")
        #expect(onlyX.signals == ["3ω"])
        let firstOnly = try option(try changed(m) { if case let .order(n) = $0.harmonic { n >= 2 } else { false } }, "3ω field sweep")
        #expect(firstOnly.state == .missing && firstOnly.missing == [ThreeOmegaStandardReader.noHigherHarmonic])
    }

    @Test("A signal on a channel nobody confirmed, or recorded twice, waits for a person and is not called missing")
    func needsConfirmation() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let m = try R.dataset(e, csv: T.csv(), conditions: R.conditions())
        let waiting = try option(try changed(m, channels: []), "3ω field sweep")
        #expect(waiting.state == .needsConfirmation && waiting.missing.isEmpty && waiting.toConfirm.joined().contains("not confirmed for this Sample"))
        let twice = try option(try R.dataset(e, csv: T.csv(harmonics: ["1", "3", "3"]), conditions: R.conditions(device: "60deg")), "3ω field sweep")
        #expect(twice.state == .needsConfirmation && twice.toConfirm.joined().contains("two lock-ins record 3ω"))
    }

    @Test("PPMS files: a DC Hall loop is an AHE measurement and a warm-up an RT one, per confirmed channel")
    func ppms() throws {
        let e = try P2a.makeEnv(enabled: ["RT", "AHE"]); defer { P2a.cleanup(e) }
        try P2a.writeBook(e, RTFixtures.defaultBookText())
        func resolved(_ bytes: Data, _ name: String, _ workflow: String) throws -> ResolvedMeasurement {
            let source = try P2a.ingest(e, name: name, bytes: bytes, workflow: workflow, channels: ["ch2"])
            return try P2a.resolve(e, try #require(try P2a.standardize(e, source, name: name).datasetIDs.first))
        }
        let hall = try resolved(WP4AHEClosedLoopTests.ahe41(), "ch2_smp_AHE_10K.dat", "AHE")
        let ahe = try option(hall, "AHE")
        #expect(ahe.state == .available && ahe.signals == ["ch2"])
        let lockIn = try option(hall, "3ω field sweep")
        #expect(lockIn.state == .missing && lockIn.missing.contains(ThreeOmegaStandardReader.noHigherHarmonic))
        #expect(try ThreeOmegaStandardReader.notAFieldSweep(hall) == ThreeOmegaStandardReader.noHigherHarmonic)
        #expect(try option(try changed(hall, channels: []), "AHE").state == .needsConfirmation)

        let warmUp = try resolved(RTFixtures.ppms(), "ch2_smp_RT.dat", "RT")
        let rt = try option(warmUp, "RT")
        #expect(rt.state == .available && rt.signals == ["ch2"])
        #expect(try option(warmUp, "AHE").state == .missing)
        #expect(try option(try changed(warmUp, channels: []), "RT").state == .needsConfirmation)
    }

    @Test("Under another name the file is still found by its Sample, analysed and drawn with the same numbers")
    func otherName() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try t.add(e, device: "0deg", csv: T.csv())
        let b = try t.add(e, device: "30deg", csv: T.csv(salt: 1))
        let selection = A.Selection(sampleUIDs: [e.s.uidA])
        let named = try t.analyze(e, samples: [e.s.uidA])
        let drawn = try ThreeOmegaStandardFigureRun.load(selection: selection, rootURL: e.root, service: e.service)
        #expect(try A.list(rootURL: e.root, service: e.service).otherDatasets == 0)

        try rename(e, source: a.source, to: "ahe")
        let before = try t.snapshot(e.root)
        let renamed = try t.analyze(e, samples: [e.s.uidA])
        #expect(named.counts.analyzed == 2 && renamed.counts == named.counts)
        #expect(renamed.sweeps.sorted { ($0.datasetID, $0.harmonic) < ($1.datasetID, $1.harmonic) }
            == named.sweeps.sorted { ($0.datasetID, $0.harmonic) < ($1.datasetID, $1.harmonic) })
        #expect(try t.analyze(e, datasets: [a.dataset]).counts.analyzed == 1)
        let redrawn = try ThreeOmegaStandardFigureRun.load(selection: selection, rootURL: e.root, service: e.service)
        #expect(redrawn.inputs == drawn.inputs && redrawn.reads.count == 2)

        // The list searches by name, and says how many tables it leaves out.
        let listed = try A.list(rootURL: e.root, service: e.service)
        #expect(listed.datasets.map(\.datasetID) == [b.dataset] && listed.otherDatasets == 1)
        #expect(try t.snapshot(e.root) == before)
    }

    @Test("analyze options answers per Dataset, says what it could not judge, and writes nothing")
    func command() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try t.add(e, device: "0deg", csv: T.csv())
        try rename(e, source: a.source, to: "ahe")
        let before = try t.snapshot(e.root)
        let answer = try t.cli(["options", "--sample", e.s.uidA], library: e.root)
        #expect(answer.exitCode == 0)
        let report = try JSONDecoder().decode(Run.Report.self, from: Data(try #require(answer.output).utf8))
        let item = try #require(report.datasets.first)
        #expect(report.state == "done" && report.datasets.count == 1 && item.datasetID == a.dataset && item.workflowName == "ahe")
        #expect(item.analyses.first?.state == .available && item.analyses.map(\.analysis) == ["3ω field sweep", "AHE", "RT", "IV", "XY Rotation"])

        let unknown = try t.cli(["options", "--dataset", "\(a.dataset),no-such-dataset"], library: e.root)
        #expect(unknown.exitCode == 1 && unknown.output?.contains("no-such-dataset") == true)
        #expect(throws: (any Error).self) { try t.cli(["options"], library: e.root) }
        #expect(try t.snapshot(e.root) == before)
    }
}
