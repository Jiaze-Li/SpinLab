import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #645: a curated 3ω finding, saved as the Sample note (plus, when one chart decides it, an existing saved Plot),
/// from a local preview through an isolated V2 Library. Numbers come from the read-only analysis (#646).
/// The confirmed save goes through the app's own save with automatic publishing switched on; the publisher at the end of
/// that path is an inert recorder, so no script, repository or site is ever reached.
/// Synthetic data only. With `SPINLAB_BRIEF_DEMO_DIR` set, the two Libraries and previews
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

    /// The only thing replaced on the save → automatic publish path: records what would have been published.
    final class InertPublisher: WebLibraryPublishingCapability, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [(library: String, web: String)] = []
        var calls: [(library: String, web: String)] { lock.withLock { recorded } }

        func publishWebLibrary(publishRootURL: URL, libraryRootURL: URL, webRepoURL: URL, approvedRemovals: String?,
                               onOutput: @escaping @Sendable (WebLibraryPublishOutputKind, String) -> Void) async throws -> Int32 {
            lock.withLock { recorded.append((libraryRootURL.path, webRepoURL.path)) }
            return 0
        }
    }

    struct App {
        let state: SpinLabAppState
        let publisher: InertPublisher
    }

    /// A real app state on a sandbox Library whose saved settings name a Web Repository (a throwaway folder), with
    /// automatic publishing on, as in the real window. `isolated` loads those settings the way an isolated launch does.
    func app(library: URL, webRepo: URL, work: URL, isolated: Bool) throws -> App {
        let config = IsolatedLaunch.canonical(work.appending(path: isolated ? "isolated-config" : "config", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let settingsURL = config.appending(path: "library_settings.json")
        var settings = LibrarySettings.default
        settings.rootPath = library.path
        settings.webLibraryRepoPath = webRepo.path
        try LibrarySettingsStore(settingsURL: settingsURL, isolation: nil).save(settings)

        let rules = RulesBookSettings(internalPaths: AppInternalPaths(appSupportDirectoryURL: config))
        rules.configure(url: makeSeededRulesTempDirectory(prefix: "SL-brief-rules").directoryURL)
        let publisher = InertPublisher()
        let environment = AppEnvironment(
            persistence: LocalPersistenceStub(),
            inboxImportFilter: InboxImportFilterService(),
            libraryArchiveScan: LibraryArchiveScanService(rootURL: work.appending(path: "scan", directoryHint: .isDirectory)),
            sampleRegistry: SnapshotSampleRegistryIndex(snapshot: .empty()),
            registrySubstrateRules: RegistrySubstrateRuleBook(),
            routingCapabilities: .live,
            ruleRuntime: DefaultRuleRuntimeCapability(),
            dataActor: SpinLabDataActor(),
            webLibraryPublisher: publisher,
            isIsolatedLaunch: { true }
        )
        let isolation = isolated
            ? IsolatedLaunch.Configuration(configDirectory: config, libraryRoot: IsolatedLaunch.canonical(library))
            : nil
        let state = SpinLabAppState(environment: environment, rulesBookSettings: rules,
                                    librarySettingsStore: LibrarySettingsStore(settingsURL: settingsURL, isolation: isolation))
        state.publish.autoPublishEnabled = true
        state.publish.autoPublishDelay = .milliseconds(200)
        return App(state: state, publisher: publisher)
    }

    /// Longer than the automatic publish waits after a change (0.2 s here), and until nothing is owed or running any
    /// more, so a request still owed would have arrived.
    func settle(_ app: App) async throws {
        try await Task.sleep(for: .milliseconds(500))
        #expect(await MainActorPolling.wait(polls: 1500, interval: .milliseconds(20)) {
            !app.state.publish.hasPendingWholeLibraryAutoPublish && !app.state.publish.isRunning
        })
    }

    func sample(_ f: ThreeOmegaAutoPlotTests.Fixture) throws -> LibrarySample {
        let index = try f.e.s.store.syncIndexFromFilesystem(rootURL: f.root)
        return try #require(index.samples.first { $0.sampleUID == f.uid })
    }

    @Test("Preview writes nothing; one confirmed save publishes at most once; repeats and failures add nothing", arguments: ["nochart", "chart"])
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

        // Isolation comes before any write: with the same saved settings, an isolated launch has no publish target.
        let work = FileManager.default.temporaryDirectory.appending(path: "brief-app-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: work) }
        let webRepo = work.appending(path: "web-repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: webRepo.appending(path: ".git"), withIntermediateDirectories: true)
        let untouchedCopy = work.appending(path: "isolated-library", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: f.root, to: untouchedCopy)

        let sampleBefore = try sample(f)
        let text = finding + "\n\n" + Self.oldNote

        let isolated = try app(library: untouchedCopy, webRepo: webRepo, work: work, isolated: true)
        #expect(isolated.state.library.librarySettings.webLibraryRepoPath == nil)
        #expect(isolated.state.saveSampleNotes(sample: sampleBefore, notes: text))
        #expect(!isolated.state.saveSampleNotes(sample: sampleBefore, notes: text))
        try await settle(isolated)
        #expect(isolated.publisher.calls.isEmpty)
        #expect(isolated.state.publish.outcome == .idle)

        // The same save where publishing is configured: the preview names where it would go and who would see it.
        let live = try app(library: f.root, webRepo: webRepo, work: work, isolated: false)
        let destination = try #require(live.state.library.librarySettings.webLibraryRepoPath)
        let fullPreview = """
        Would write: the Note of Sample \(sampleBefore.displayName), above its existing text.
        Library: \(f.root.path) (synthetic sandbox).
        Then: the app's automatic publish to the Web Repository \(destination).
        Visibility: everyone who can open the Web Library site sees the Note.
        Doubts: synthetic data; the judgment is not confirmed.

        \(finding)
        """
        let sampleJSON = f.e.s.store.v2SampleDirectoryURL(f.root, sampleUID: f.uid).appending(path: "sample.json")

        // A save that cannot be written fails visibly, changes nothing and publishes nothing.
        let folder = sampleJSON.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        let unwritten = try Data(contentsOf: sampleJSON)
        #expect(!live.state.saveSampleNotes(sample: sampleBefore, notes: text))
        #expect(live.state.library.libraryDrawerError != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        #expect(try Data(contentsOf: sampleJSON) == unwritten)
        try await settle(live)
        #expect(live.publisher.calls.isEmpty)

        // Recovery: the confirmed save works, and reaches the publisher once, with the previewed destination.
        #expect(live.state.saveSampleNotes(sample: sampleBefore, notes: text))
        try await settle(live)
        #expect(live.publisher.calls.map(\.web) == [destination])
        #expect(live.publisher.calls.map(\.library) == [f.root.path])

        // The same confirmation again is refused as stale: no second copy and no second publish.
        let saved = try Data(contentsOf: sampleJSON)
        #expect(!live.state.saveSampleNotes(sample: sampleBefore, notes: text))
        #expect(live.state.library.libraryDrawerError != nil)
        try await settle(live)
        #expect(try Data(contentsOf: sampleJSON) == saved)
        #expect(live.publisher.calls.count == 1)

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
            try Data(fullPreview.utf8).write(to: dir.appending(path: "preview-full.txt"))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: dir.appending(path: "analysis.json"))
        }
    }
}
