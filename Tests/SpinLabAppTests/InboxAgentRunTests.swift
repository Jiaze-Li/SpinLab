import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #601: the one-step run (gate, trial record, archive + import, input to the Trash), #607 (saved archive folders
/// checked again at preview time) and #608 (strict command words). Synthetic folders and test Libraries only; the
/// Trash is a temporary folder here.
@Suite("InboxAgent one-step run", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct InboxAgentRunTests {
    // MARK: - Fixtures

    private static func tempFolder(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-agent-run-\(tag)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private static func write(_ text: String, _ relative: String, in root: URL) throws {
        let url = root.appending(path: relative, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func exists(_ relative: String, in root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: relative, directoryHint: .notDirectory).path)
    }

    /// Every file under `root` with its bytes' hash, without SQLite's transient side files.
    private static func treeState(_ root: URL) -> [String: String] {
        var state: [String: String] = [:]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return state }
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasSuffix("-wal") || name.hasSuffix("-shm") { continue }
            let relative = InboxAgentMeasurementScanner.relativePath(of: url, root: root)
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            state[relative] = isFile ? AssetHashing.sha256Hex((try? Data(contentsOf: url)) ?? Data()) : "dir"
        }
        return state
    }

    private static func makeService() -> InboxAgentPreviewService {
        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        return InboxAgentPreviewService(
            importPipeline: pipeline,
            draftBuilder: InboxConfirmationDraftBuilder(
                metadataExtension: pipeline.metadataExtension,
                sampleRegistry: SnapshotSampleRegistryIndex(snapshot: .empty()),
                workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
            )
        )
    }

    static let ready = "PN501_001_0deg_3w_FT_5K.csv"
    static let readyArchived = "3w/PN501 001/0deg/PN501_001_0deg_3w_FT_5K.csv"
    static let newSample = "PN999_001_0deg_3w_FT_5K.csv"

    /// One synthetic run: input, a PN archive folder with its type folder, a test Library, a trial record and a Trash.
    struct World {
        var input: URL
        var archive: URL
        var trash: URL
        var ledgerFolder: URL
        var scenario: AssetTestSupport.Scenario
        var store: InboxAgentTrialStore { .init(url: ledgerFolder.appending(path: InboxAgentTrialStore.fileName)) }

        func request(answers: InboxAgentAnswers? = nil) -> InboxAgentPreviewService.Request {
            .init(inputRoot: input, libraryRoot: scenario.root, archiveRoot: nil, prefixArchiveRoots: ["PN": archive], answers: answers, rulesBook: "seeded")
        }

        func service() -> InboxAgentRunService {
            let preview = InboxAgentRunTests.makeService()
            var applier = InboxAgentApplyService(previewService: preview, workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions)
            let trash = trash
            applier.trashInputFile = { url in
                try FileManager.default.moveItem(at: url, to: trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
            }
            applier.removeInputFile = { _ in Issue.record("the one-step run deleted an input file instead of moving it to the Trash") }
            return InboxAgentRunService(applier: applier, store: store)
        }

        func run(confirm: String? = nil, answers: InboxAgentAnswers? = nil) throws -> InboxAgentRunResult {
            try service().run(.init(preview: request(answers: answers), confirm: confirm))
        }

        func remove() { [input, archive, trash, ledgerFolder, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
    }

    private static func world() throws -> World {
        let archive = try tempFolder("archive")
        try FileManager.default.createDirectory(at: archive.appending(path: "3w"), withIntermediateDirectories: true)
        return World(
            input: try tempFolder("input"), archive: archive, trash: try tempFolder("trash"), ledgerFolder: try tempFolder("ledger"),
            scenario: try AssetTestSupport.makeScenario()
        )
    }

    private static func seed(_ world: World, matches: Int) throws {
        var ledger = InboxAgentTrialLedger()
        ledger.consecutiveMatches = matches
        try world.store.save(ledger)
    }

    // MARK: - Trial mode

    @Test("trial: a ready batch stops with nothing written; confirming it archives, imports, trashes and counts a match")
    func trialConfirmMatches() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            defer { world.remove() }
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)
            let before = [Self.treeState(world.input), Self.treeState(world.archive), Self.treeState(world.scenario.root)]

            let stop = try world.run()

            #expect(stop.state == "needsConfirmation")
            #expect(stop.mode == "needsConfirmation" && stop.consecutiveMatches == 0)
            #expect(stop.judgment.autoApply, "problems: \(stop.judgment.problems)")
            #expect(stop.apply == nil)
            #expect([Self.treeState(world.input), Self.treeState(world.archive), Self.treeState(world.scenario.root)] == before)
            #expect(try world.store.load().pending.count == 1)
            #expect(stop.summary.contains("--confirm \(stop.planDigest)") && stop.summary.contains("0 of 10"))

            let done = try world.run(confirm: stop.planDigest)

            #expect(done.state == "applied")
            #expect(done.confirmation == "match")
            #expect(done.consecutiveMatches == 1 && done.mode == "needsConfirmation")
            #expect(Self.exists(Self.readyArchived, in: world.archive))
            #expect(done.apply?.library.stored == 1)
            #expect(done.apply?.cleanup?.movedToTrash == 1 && done.apply?.cleanup?.deleted == 0)
            #expect(!Self.exists(Self.ready, in: world.input))
            #expect(try FileManager.default.contentsOfDirectory(atPath: world.trash.path).contains { $0.hasSuffix(Self.ready) })
            let ledger = try world.store.load()
            #expect(ledger.pending.isEmpty && ledger.history.last?.kind == "match")
        }
    }

    @Test("trial: confirming an edited plan, or a batch judged not ready, is a mismatch and the count starts again")
    func trialMismatches() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            defer { world.remove() }
            try Self.seed(world, matches: 7)
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)
            try Self.write("t,v\n3,4\n", Self.newSample, in: world.input)

            let stop = try world.run()
            #expect(stop.state == "needsConfirmation" && !stop.judgment.autoApply)
            #expect(stop.judgment.problems.contains { $0.kind == "sample" && $0.subject == Self.newSample })
            #expect(stop.judgment.problems.contains { $0.kind == "question" })

            // The researcher skips the unknown sample: an edit, so the confirmed plan is not the one first judged.
            let answers = InboxAgentAnswers(answers: [.init(question: "sample:pn999 001", sampleUID: nil, workflowID: nil, skip: true)])
            let edited = try world.run(answers: answers)
            #expect(edited.planDigest != stop.planDigest)
            let done = try world.run(confirm: edited.planDigest, answers: answers)

            #expect(done.confirmation == "mismatch")
            #expect(done.consecutiveMatches == 0 && done.mode == "needsConfirmation")
            #expect(try world.store.load().history.last?.kind == "mismatch")
        }
    }

    @Test("confirm is refused without a recorded judgment and is stale when the batch changed; nothing is written")
    func confirmGuards() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            defer { world.remove() }
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)

            let early = try world.run(confirm: "0000")
            #expect(early.state == "refused")

            let stop = try world.run()
            try Self.write("t,v\n9,9\n", Self.ready, in: world.input)
            let before = [Self.treeState(world.input), Self.treeState(world.archive), Self.treeState(world.scenario.root)]
            let stale = try world.run(confirm: stop.planDigest)

            #expect(stale.state == "stale" && stale.apply == nil)
            #expect([Self.treeState(world.input), Self.treeState(world.archive), Self.treeState(world.scenario.root)] == before)
            #expect(try world.store.load().consecutiveMatches == 0)
        }
    }

    // MARK: - Auto mode

    @Test("after 10 matching batches a ready batch runs end to end: archived, imported, input moved to the Trash")
    func autoRunsReadyBatch() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            defer { world.remove() }
            try Self.seed(world, matches: InboxAgentTrialLedger.threshold)
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)

            let result = try world.run()

            #expect(result.state == "applied" && result.mode == "auto")
            #expect(Self.exists(Self.readyArchived, in: world.archive))
            #expect(result.apply?.library.stored == 1)
            #expect(result.apply?.cleanup?.movedToTrash == 1)
            #expect(!Self.exists(Self.ready, in: world.input))
            #expect(try FileManager.default.contentsOfDirectory(atPath: world.trash.path).count == 1)
            #expect(result.summary.contains("moved to the Trash") && result.summary.contains("Auto mode is on"))
            #expect(try world.store.load().history.last?.kind == "autoApplied")
        }
    }

    @Test("auto mode: a batch with a new sample stops, writes nothing, lists every problem; a corrected batch resets to 0")
    func autoStopsAndCorrectionResets() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            defer { world.remove() }
            try Self.seed(world, matches: 12)
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)
            try Self.write("t,v\n3,4\n", Self.newSample, in: world.input)
            try Self.write("t,v\n5,6\n", "PN998_001_0deg_3w_FT_5K.csv", in: world.input)
            let before = [Self.treeState(world.input), Self.treeState(world.archive), Self.treeState(world.scenario.root)]

            let stop = try world.run()

            #expect(stop.state == "stopped" && stop.mode == "auto")
            #expect(stop.apply == nil)
            #expect([Self.treeState(world.input), Self.treeState(world.archive), Self.treeState(world.scenario.root)] == before)
            let subjects = Set(stop.judgment.problems.filter { $0.kind == "sample" }.map(\.subject))
            #expect(subjects == [Self.newSample, "PN998_001_0deg_3w_FT_5K.csv"])

            let answers = InboxAgentAnswers(answers: [
                .init(question: "sample:pn999 001", sampleUID: nil, workflowID: nil, skip: true),
                .init(question: "sample:pn998 001", sampleUID: nil, workflowID: nil, skip: true),
            ])
            let corrected = try world.run(answers: answers)
            let done = try world.run(confirm: corrected.planDigest, answers: answers)

            #expect(done.confirmation == "mismatch")
            #expect(done.mode == "needsConfirmation" && done.consecutiveMatches == 0)
            // Back in trial: the next ready batch needs confirmation again.
            try Self.write("t,v\n7,7\n", "PN501_001_45deg_3w_FT_5K.csv", in: world.input)
            #expect(try world.run().state == "needsConfirmation")
        }
    }

    @Test("an unreadable trial record refuses the run instead of starting a fresh count")
    func corruptLedgerRefuses() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            defer { world.remove() }
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)
            try Data("not json".utf8).write(to: world.store.url)
            #expect(throws: (any Error).self) { _ = try world.run() }
            #expect(Self.exists(Self.ready, in: world.input))
        }
    }

    @Test("the ledger keeps a batch's first judgment and turns auto on at the threshold")
    func ledgerRules() {
        var ledger = InboxAgentTrialLedger()
        let date = Date(timeIntervalSince1970: 0)
        ledger.recordJudgment(input: "/in", planDigest: "a", decision: "autoApply", at: date)
        ledger.recordJudgment(input: "/in", planDigest: "b", decision: "stop", at: date)
        #expect(ledger.pending["/in"]?.planDigest == "a")
        #expect(ledger.recordConfirmation(input: "/in", planDigest: "a", at: date) == true)
        #expect(ledger.recordConfirmation(input: "/in", planDigest: "a", at: date) == nil)
        for index in 1..<InboxAgentTrialLedger.threshold {
            #expect(ledger.mode == "needsConfirmation")
            ledger.recordJudgment(input: "/in\(index)", planDigest: "d", decision: "autoApply", at: date)
            _ = ledger.recordConfirmation(input: "/in\(index)", planDigest: "d", at: date)
        }
        #expect(ledger.mode == "auto")
        ledger.reset(reason: "corrected", at: date)
        #expect(ledger.mode == "needsConfirmation" && ledger.consecutiveMatches == 0)
    }

    // MARK: - #607: saved archive folders checked at preview time

    @Test("#607: a saved archive folder inside the input folder is reported for its prefix and never auto-applied")
    func archiveFolderInsideInput() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            defer { world.remove() }
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)
            try Self.write("old", "archivePN/3w/PN501 001/0deg/PN501_001_45deg_3w_FT_5K.csv", in: world.input)
            var request = world.request()
            request.prefixArchiveRoots = ["PN": world.input.appending(path: "archivePN")]

            let preview = Self.makeService().preview(request)

            let measurement = try #require(preview.measurements.first { $0.analysisInput == Self.ready })
            #expect(measurement.personalArchive.plan == "noArchiveRoot")
            #expect(measurement.personalArchive.prefix == "PN")
            #expect(measurement.personalArchive.detail?.contains("inside the input folder") == true)
            #expect(preview.questions.contains { $0.id == "archive-root:PN" && $0.why.contains("inside the input folder") })
            #expect(preview.inputCleanup.allSatisfy { $0.action == "keep" })
            let judgment = InboxAgentAutoGate.judge(preview)
            #expect(!judgment.autoApply)
            #expect(judgment.problems.contains { $0.kind == "archive" && $0.detail.contains("inside the input folder") })
        }
    }

    @Test("#607: a saved folder that now holds the Library is refused with the reason and never auto-applied")
    func savedFolderNowAroundLibrary() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            defer { world.remove() }
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)
            var request = world.request()
            request.prefixArchiveRoots = ["PN": world.scenario.root.deletingLastPathComponent()]

            let preview = Self.makeService().preview(request)

            let measurement = try #require(preview.measurements.first)
            #expect(measurement.personalArchive.plan == "noArchiveRoot")
            #expect(measurement.personalArchive.detail?.contains("Library") == true)
            #expect(!InboxAgentAutoGate.judge(preview).autoApply)
        }
    }

    // MARK: - Command line (#608 strict words, run, trial)

    private static func environment(_ world: World, settings: URL) throws -> InboxAgentCommandLine.Environment {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.makeService = { Self.makeService() }
        environment.settingsStore = LibrarySettingsStore(settingsURL: settings.appending(path: "library_settings.json"))
        environment.trialStore = world.store
        let trash = world.trash
        environment.trashInputFile = { url in
            try FileManager.default.moveItem(at: url, to: trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
        }
        var stored = environment.settingsStore.load()
        stored.archiveRootsByPrefix = ["PN": world.archive.path]
        try environment.settingsStore.save(stored)
        return environment
    }

    @Test("the command line runs, stops with exit 4, confirms with exit 0, and reports mode and count")
    func commandLineRunAndTrial() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            let settings = try Self.tempFolder("settings")
            defer { world.remove(); try? FileManager.default.removeItem(at: settings) }
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)
            let environment = try Self.environment(world, settings: settings)
            let base = ["SpinLab", "--inbox-agent", "run", "--input", world.input.path, "--library", world.scenario.root.path]
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            let first = try InboxAgentCommandLine.run(command: "run", arguments: base, environment: environment)
            #expect(first.exitCode == 4)
            let firstText = try #require(first.output)
            let stop = try decoder.decode(InboxAgentRunResult.self, from: Data(firstText.utf8))
            #expect(stop.state == "needsConfirmation")

            let second = try InboxAgentCommandLine.run(command: "run", arguments: base + ["--confirm", stop.planDigest], environment: environment)
            #expect(second.exitCode == 0)
            #expect(Self.exists(Self.readyArchived, in: world.archive))

            let status = try InboxAgentCommandLine.run(command: "trial", arguments: ["SpinLab", "--inbox-agent", "trial", "status"], environment: environment)
            let statusText = try #require(status.output)
            let report = try #require(try JSONSerialization.jsonObject(with: Data(statusText.utf8)) as? [String: Any])
            #expect(report["mode"] as? String == "needsConfirmation")
            #expect(report["consecutiveMatches"] as? Int == 1)
            #expect(report["threshold"] as? Int == 10)

            _ = try InboxAgentCommandLine.run(command: "trial", arguments: ["SpinLab", "--inbox-agent", "trial", "reset", "--reason", "test"], environment: environment)
            #expect(try world.store.load().consecutiveMatches == 0)
        }
    }

    @Test("#608: run, trial and archive-folders refuse missing, extra, repeated and unknown words; valid calls still work")
    func strictWords() throws {
        let world = try Self.world()
        let settings = try Self.tempFolder("settings")
        defer { world.remove(); try? FileManager.default.removeItem(at: settings) }
        let environment = try Self.environment(world, settings: settings)
        func refused(_ command: String, _ words: [String], says text: String) {
            do {
                _ = try InboxAgentCommandLine.run(command: command, arguments: ["SpinLab", "--inbox-agent", command] + words, environment: environment)
                Issue.record("accepted: \(command) \(words)")
            } catch {
                #expect(error.localizedDescription.contains(text), "\(command) \(words): \(error.localizedDescription)")
                #expect(error.localizedDescription.contains("Usage:"))
            }
        }
        let settingsBefore = try Data(contentsOf: environment.settingsStore.settingsURL)

        refused("archive-folders", [], says: "needs an action")
        refused("archive-folders", ["lsit"], says: "Unknown archive-folders action lsit")
        refused("archive-folders", ["list", "extra"], says: "Unexpected word extra")
        refused("archive-folders", ["list", "--prefix", "PN"], says: "Unknown option --prefix")
        refused("archive-folders", ["set", "--prefix", "PN"], says: "needs --prefix <PN> and --folder")
        refused("archive-folders", ["set", "--prefix", "PN", "--folder"], says: "--folder needs a value")
        refused("archive-folders", ["set", "--prefix", "PN", "--folder", world.archive.path, "--force"], says: "Unknown option --force")
        refused("archive-folders", ["set", "--prefix", "PN", "--prefix", "SL", "--folder", world.archive.path], says: "more than once")
        refused("archive-folders", ["remove"], says: "needs --prefix")
        refused("archive-folders", ["remove", "--prefix", "PN", "SL"], says: "Unexpected word SL")
        #expect(try Data(contentsOf: environment.settingsStore.settingsURL) == settingsBefore)

        refused("run", ["--input"], says: "--input needs a value")
        refused("run", ["--input", world.input.path, "--clean-input"], says: "Unknown option --clean-input")
        refused("run", ["--input", world.input.path, "extra"], says: "Unexpected word extra")
        refused("run", ["--input", world.input.path, "--input", world.input.path], says: "more than once")
        refused("trial", [], says: "needs an action")
        refused("trial", ["status", "--reason", "x"], says: "Unknown option --reason")

        // Valid calls are unchanged, including the isolated launch options anywhere after the command.
        let list = try InboxAgentCommandLine.run(command: "archive-folders", arguments: ["SpinLab", "--inbox-agent", "archive-folders", "list"], environment: environment)
        #expect(list.exitCode == 0 && list.output?.contains(world.archive.path) == true)
        let words = InboxAgentArguments.self
        let parsed = try words.parse(
            ["x", "--inbox-agent", "run", "--spinlab-isolated-config", "/c", "--input", "/i"], after: 2, values: ["--input"], usage: "u"
        )
        #expect(parsed["--input"] == "/i")
    }
}
