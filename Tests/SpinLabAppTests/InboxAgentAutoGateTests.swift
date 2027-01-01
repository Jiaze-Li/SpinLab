import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Synthetic checks of the archive gate and its saved settings.
@Suite("InboxAgent archive gate", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct InboxAgentAutoGateTests {
    // MARK: - Fixtures

    private static func tempFolder(_ tag: String) throws -> URL {
        try makeTestInputFolder("spinlab-agent-run-\(tag)")
    }

    private static func write(_ text: String, _ relative: String, in root: URL) throws {
        let url = root.appending(path: relative, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func makeService() -> InboxAgentPreviewService {
        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        return InboxAgentPreviewService(
            importPipeline: pipeline,
            draftBuilder: InboxConfirmationDraftBuilder(
                metadataExtension: pipeline.metadataExtension,
                workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
            )
        )
    }

    static let ready = "PN501_001_0deg_3w_FT_5K.csv"
    static let newSample = "PN999_001_0deg_3w_FT_5K.csv"

    struct World {
        var input: URL
        var archive: URL
        var scenario: AssetTestSupport.Scenario
        func request() -> InboxAgentPreviewService.Request {
            .init(inputRoot: input, libraryRoot: scenario.root, archiveRoot: nil, prefixArchiveRoots: ["PN": archive], answers: nil, rulesBook: "seeded")
        }

        func remove() { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
    }

    private static func world() throws -> World {
        let archive = try tempFolder("archive")
        try FileManager.default.createDirectory(at: archive.appending(path: "3w"), withIntermediateDirectories: true)
        return World(
            input: try tempFolder("input"), archive: archive,
            scenario: try AssetTestSupport.makeScenario()
        )
    }

    @Test("the relay stops and names every unknown sample")
    func reportsEveryUnknownSample() throws {
        try withSeededRulesBook { _, _ in
            let world = try Self.world()
            defer { world.remove() }
            try Self.write("t,v\n1,2\n", Self.ready, in: world.input)
            try Self.write("t,v\n3,4\n", Self.newSample, in: world.input)
            try Self.write("t,v\n5,6\n", "PN998_001_0deg_3w_FT_5K.csv", in: world.input)
            let judgment = InboxAgentAutoGate.judge(Self.makeService().preview(world.request()), keepsInput: true)
            #expect(!judgment.autoApply)
            #expect(judgment.problems.contains { $0.kind == "question" })
            let subjects = Set(judgment.problems.filter { $0.kind == "sample" }.map(\.subject))
            #expect(subjects == [Self.newSample, "PN998_001_0deg_3w_FT_5K.csv"])
        }
    }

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

    // MARK: - Archive settings

    private static func environment(_ world: World, settings: URL) throws -> InboxAgentCommandLine.Environment {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.makeService = { Self.makeService() }
        environment.settingsStore = LibrarySettingsStore(settingsURL: settings.appending(path: "library_settings.json"))
        var stored = environment.settingsStore.load()
        stored.archiveRootsByPrefix = ["PN": world.archive.path]
        stored.rootPath = world.scenario.root.path
        try environment.settingsStore.save(stored)
        return environment
    }

    @Test("#608: archive-folders refuses missing, extra, repeated and unknown words; valid calls still work")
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

        // A valid call is unchanged.
        let list = try InboxAgentCommandLine.run(command: "archive-folders", arguments: ["SpinLab", "--inbox-agent", "archive-folders", "list"], environment: environment)
        #expect(list.exitCode == 0 && list.output?.contains(world.archive.path) == true)
    }
}
