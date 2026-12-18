import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #645: a curated 3ω finding, saved as the Sample note (plus, when one chart decides it, an existing saved Plot),
/// from a local preview through an isolated V2 Library. Numbers come from the read-only analysis (#646).
/// Synthetic data only; no publisher is involved. With `SPINLAB_BRIEF_DEMO_DIR` set, the two Libraries and previews
/// are kept there for the static export and phone check (`scripts/tests/mobile_research_brief.mjs`).
@Suite("Mobile research brief", .rulesGlobalState)
@MainActor
struct MobileResearchBriefTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias A = ThreeOmegaReadOnlyAnalysis
    typealias F = ThreeOmegaReadOnlyAnalysisTests

    static let oldNote = "Older hand note: contacts re-bonded before cooldown."
    static let harmonics = ["1", "1", "3"]

    /// A square 3ω loop of ±`amplitude` volts over the hand-computed 1ω control, 2 mA rms.
    static func csv(amplitude: Double) -> Data {
        var lines = String(decoding: F.csv(harmonics: harmonics, instruments: ["8", "10"]), as: UTF8.self)
            .components(separatedBy: "\r\n").filter { !$0.isEmpty }
        let at = lines[0].components(separatedBy: ",").firstIndex(of: "sr830_10_x_v")!
        for index in 1..<lines.count {
            var cells = lines[index].components(separatedBy: ",")
            cells[at] = R.g(F.loop(index - 1, amplitude, -amplitude))
            lines[index] = cells.joined(separator: ",")
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    struct Case {
        let name: String
        let amplitudes: [(device: String, volts: Double)]
        let chart: Bool
    }

    static let cases = [
        Case(name: "nochart", amplitudes: [("0deg", 4.0e-6), ("30deg", 4.0e-6)], chart: false),
        Case(name: "chart", amplitudes: [("0deg", 8.0e-6), ("30deg", 4.0e-6)], chart: true),
    ]

    /// Judgment and limits first; measured numbers, their source and who confirmed what stay on separate lines.
    static func finding(_ report: A.Report, chartPlotID: String?) throws -> String {
        let points = try #require(report.comparisons.first { $0.harmonic == 3 }?.comparableGroups.first).points
            .sorted { $0.device < $1.device }
        let measured = points.map { "\($0.device) \(String(format: "%.3g", $0.valueOhm * 1000)) mΩ" }.joined(separator: ", ")
        let inputs = report.inputs.compactMap { input in
            input.datasetID.map { "\($0) rev \(input.datasetRevision ?? 0)" }
        }.sorted().joined(separator: "; ")
        let sweep = try #require(report.sweeps.first { $0.harmonic == 3 })
        let differs = chartPlotID != nil
        return """
        3ω finding (Agent judgment, not adopted)
        Judgment: \(differs
            ? "at 30 K the 0deg device gives twice the 3ω R_AHE of the 30deg device."
            : "0deg and 30deg show no difference in 3ω R_AHE at 30 K; no plot is needed.")
        Limits: one temperature, one current, one sweep per device; synthetic data. Not shown equivalent or different elsewhere.
        Next: \(differs ? "repeat both devices at 30 K and one more temperature." : "measure a second temperature before comparing further.")
        Measured: 3ω R_AHE (HFE): \(measured).
        Method: \(report.schema), SpinLab \(AppVersion.current), 3ω X, HFE (never replaced by window average), T = \(String(format: "%g", sweep.temperatureK)) K, I = \(String(format: "%g", sweep.currentRmsA * 1000)) mA rms.
        Datasets: \(inputs).
        Chart: \(chartPlotID.map { "saved Plot \($0)" } ?? "none").
        Confirmation: written by the Agent; judgment not confirmed by the researcher.
        """
    }

    func sample(_ f: ThreeOmegaAutoPlotTests.Fixture) throws -> LibrarySample {
        let index = try f.e.s.store.syncIndexFromFilesystem(rootURL: f.root)
        return try #require(index.samples.first { $0.sampleUID == f.uid })
    }

    @Test("Preview writes nothing; one confirmed save keeps old results; repeats and failures add nothing", arguments: ["nochart", "chart"])
    func previewSaveReopen(name: String) async throws {
        let scenario = try #require(Self.cases.first { $0.name == name })
        let base = ThreeOmegaAutoPlotTests()
        let f = try base.makeFixture(); defer { base.cleanup(f) }
        // The identity the app gives every Library it opens; the web page needs it for Note editing.
        _ = try LibraryIdentityService.ensureLibraryId(rootURL: f.root, libraryStore: f.e.s.store)
        var datasets: [String] = [], sources: [String] = []
        for (device, volts) in scenario.amplitudes {
            let resolved = try R.dataset(f.e, csv: Self.csv(amplitude: volts), conditions: R.conditions(device: device, temperature: "30", current: nil))
            datasets.append(resolved.identity.datasetID)
            sources.append(resolved.identity.sourceID)
        }

        // The chart case keeps the one deciding Plot, the 3ω device comparison, drawn and saved by the product.
        var chartPlotID: String?
        if scenario.chart {
            _ = try base.applyPreset(f, enabled: false, harmonic: 3)
            let run = await ThreeOmegaBatchPlotRun.run(batch: [f.uid: Set(sources)], rootURL: f.root, service: f.service)
            #expect(run.state == "done", "\(run)")
            for plot in try base.plots(f) {
                if plot.stored.manifest.science.methodID.contains("vs_device") {
                    chartPlotID = plot.row.record.id
                } else {
                    let plan = try f.service.planAssetDeletion(target: .plot(plot.row.record.id), rootURL: f.root)
                    _ = try f.service.commitAssetDeletion(target: .plot(plot.row.record.id), plan: plan, operationID: UUID().uuidString, rootURL: f.root)
                }
            }
            #expect(try f.service.listPlots(rootURL: f.root).map(\.record.id) == [try #require(chartPlotID)])
        }

        // Old results that must stay readable: a hand-entered Sample Result and an earlier note.
        let results = LibraryResultService(libraryStore: f.e.s.store)
        let definition = try results.createDefinition(name: "Rxx", unit: "Ω", qualifier: "300 K", rootURL: f.root)
        _ = try results.setValue(sample: try sample(f), definitionID: definition.definitionID, newValue: 165, expectedCurrent: nil, rootURL: f.root)
        let notes = LibraryNoteService(libraryStore: f.e.s.store)
        _ = try notes.setNote(sample: try sample(f), newNotes: Self.oldNote, expectedNotesHash: nil, rootURL: f.root)

        // Preview: analysis and text only. Not saving it (cancel) leaves every Library byte as it was.
        let reader = F()
        let before = try reader.snapshot(f.root)
        let report = try A.run(selection: .init(datasetIDs: datasets), rootURL: f.root, service: f.service)
        #expect(report.state == "done" && report.counts.analyzed == 2, "\(report)")
        let finding = try Self.finding(report, chartPlotID: chartPlotID)
        #expect(try reader.snapshot(f.root) == before)

        // One confirmed save: the finding goes above the older note.
        let baseline = LibraryNoteService.notesHash(for: Self.oldNote)
        let text = finding + "\n\n" + Self.oldNote
        let sampleBefore = try sample(f)
        let sampleJSON = f.e.s.store.v2SampleDirectoryURL(f.root, sampleUID: f.uid).appending(path: "sample.json")

        // A save that cannot be written fails visibly, changes nothing, and works once the folder is writable again.
        let folder = sampleJSON.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        let unwritten = try Data(contentsOf: sampleJSON)
        #expect(throws: (any Error).self) {
            _ = try notes.setNote(sample: sampleBefore, newNotes: text, expectedNotesHash: baseline, rootURL: f.root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        #expect(try Data(contentsOf: sampleJSON) == unwritten)
        _ = try notes.setNote(sample: sampleBefore, newNotes: text, expectedNotesHash: baseline, rootURL: f.root)

        // The same confirmation again is refused as stale and adds no second copy.
        let saved = try Data(contentsOf: sampleJSON)
        #expect(throws: LibraryNoteError.self) {
            _ = try notes.setNote(sample: sampleBefore, newNotes: text, expectedNotesHash: baseline, rootURL: f.root)
        }
        #expect(try Data(contentsOf: sampleJSON) == saved)

        // Reopened from disk: authorship and confirmation state stay distinct; the old note and Result are intact.
        let reopened = try sample(f)
        #expect(reopened.notes == text)
        #expect(text.components(separatedBy: "3ω finding (Agent judgment").count == 2)
        #expect(reopened.results?[definition.definitionID]?.value == 165)
        #expect(reopened.results?.count == 1)

        if let out = ProcessInfo.processInfo.environment["SPINLAB_BRIEF_DEMO_DIR"] {
            let dir = URL(fileURLWithPath: out, isDirectory: true).appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: f.root, to: dir.appending(path: "library"))
            try Data(finding.utf8).write(to: dir.appending(path: "preview.txt"))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: dir.appending(path: "analysis.json"))
        }
    }
}
