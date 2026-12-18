import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #599: the Library settings' "batch prefix -> personal archive folder" list decides where the Inbox Agent archives when
/// no --archive-root is given. Synthetic folders and test Libraries only.
@Suite("InboxAgent archive folders per batch prefix", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct InboxAgentArchiveFoldersTests {
    private static func tempFolder(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-agent-prefix-\(tag)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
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
                sampleRegistry: SnapshotSampleRegistryIndex(snapshot: .empty()),
                workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
            )
        )
    }

    private static let inLibrary = "PN501_001_0deg_3w_FT_5K.csv"
    private static let otherPrefix = "SL777_001_0deg_3w_FT_5K.csv"

    private static func writeInput(in input: URL) throws {
        try write("t,v\n1,2\n", inLibrary, in: input)
        try write("t,v\n5,6\n", otherPrefix, in: input)
    }

    /// An archive folder that already has its measurement type folder, as a real personal archive does.
    private static func archiveFolder(_ tag: String) throws -> URL {
        let url = try tempFolder(tag)
        try FileManager.default.createDirectory(at: url.appending(path: "3w"), withIntermediateDirectories: true)
        return url
    }

    private static func request(
        input: URL, library: URL, explicit: URL? = nil, byPrefix: [String: URL]
    ) -> InboxAgentPreviewService.Request {
        .init(inputRoot: input, libraryRoot: library, archiveRoot: explicit, prefixArchiveRoots: byPrefix, answers: nil, rulesBook: "seeded")
    }

    @Test("each measurement goes to the folder of its batch prefix; a prefix without a folder is reported, not guessed")
    func routesByPrefix() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let pn = try Self.archiveFolder("pn")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, pn, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeInput(in: input)

            let plan = Self.makeService().preview(Self.request(input: input, library: scenario.root, byPrefix: ["PN": pn]))

            let mapped = try #require(plan.measurements.first { $0.analysisInput == Self.inLibrary })
            #expect(mapped.personalArchive.plan == "copy" && mapped.personalArchive.prefix == "PN")
            #expect(mapped.personalArchive.destination == "3w/PN501 001/0deg")
            #expect(mapped.personalArchive.rootID != nil)
            let unmapped = try #require(plan.measurements.first { $0.analysisInput == Self.otherPrefix })
            #expect(unmapped.personalArchive.plan == "noArchiveRoot")
            #expect(unmapped.personalArchive.detail?.contains("SL") == true)
            #expect(plan.archive.state == "given")
            #expect(plan.questions.contains { $0.kind == "archiveRoot" })
        }
    }

    @Test("--archive-root wins over the settings; no folder anywhere gives the old no-archive-root answer")
    func commandLineWinsAndNothingIsGuessed() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let pn = try Self.archiveFolder("pn")
            let explicit = try Self.tempFolder("explicit")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, pn, explicit, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeInput(in: input)
            let service = Self.makeService()

            let withExplicit = service.preview(Self.request(input: input, library: scenario.root, explicit: explicit, byPrefix: ["PN": pn]))
            let same = service.preview(Self.request(input: input, library: scenario.root, explicit: explicit, byPrefix: [:]))
            #expect(withExplicit.planDigest == same.planDigest)
            #expect(withExplicit.measurements.allSatisfy { $0.personalArchive.prefix == nil })

            let none = service.preview(Self.request(input: input, library: scenario.root, byPrefix: [:]))
            #expect(none.archive.state == "notGiven")
            #expect(none.measurements.allSatisfy { $0.personalArchive.plan == "noArchiveRoot" && $0.personalArchive.detail == nil })
        }
    }

    @Test("a folder that is missing, around the Library, or outside the isolated folders is refused")
    func refusedFolders() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let pn = try Self.archiveFolder("pn")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, pn, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeInput(in: input)
            let service = Self.makeService()
            func state(_ folder: URL, allowed: @escaping (URL) -> Bool = { _ in true }) throws -> InboxAgentPreview.ArchivePlan {
                var request = Self.request(input: input, library: scenario.root, byPrefix: ["PN": folder])
                request.archiveRootAllowed = allowed
                return try #require(service.preview(request).measurements.first { $0.analysisInput == Self.inLibrary }).personalArchive
            }
            #expect(try state(pn.appending(path: "missing")).plan == "noArchiveRoot")
            #expect(try state(scenario.root).detail?.contains("Library") == true)
            #expect(try state(scenario.root.deletingLastPathComponent()).plan == "noArchiveRoot")
            #expect(try state(pn, allowed: { _ in false }).detail?.contains("isolated") == true)
            #expect(try state(pn).plan == "copy")
        }
    }

    @Test("a confirmed run writes each measurement only into the folder of its prefix")
    func applyUsesTheMappedFolder() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let pn = try Self.archiveFolder("pn")
            let sl = try Self.archiveFolder("sl")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, pn, sl, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeInput(in: input)
            let service = Self.makeService()
            let request = Self.request(input: input, library: scenario.root, byPrefix: ["PN": pn, "SL": sl])
            let plan = service.preview(request)
            let applier = InboxAgentApplyService(previewService: service, workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions)

            let result = applier.apply(.init(preview: request, confirmedPlan: plan))

            #expect(result.measurements.first { $0.analysisInput == Self.inLibrary }?.archive.state == "done")
            #expect(FileManager.default.fileExists(atPath: pn.appending(path: "3w/PN501 001/0deg/\(Self.inLibrary)").path))
            #expect(!FileManager.default.fileExists(atPath: sl.appending(path: "3w/PN501 001/0deg/\(Self.inLibrary)").path))
            #expect(!FileManager.default.fileExists(atPath: pn.appending(path: Self.otherPrefix).path))

            // Pointing the prefix at another folder changes the plan, so the old confirmation no longer runs.
            let moved = service.preview(Self.request(input: input, library: scenario.root, byPrefix: ["PN": sl, "SL": sl]))
            #expect(moved.planDigest != plan.planDigest)
        }
    }

    @Test("the command line uses the saved folders when --archive-root is absent, and refuses ones outside an isolated launch")
    func commandLineReadsSettings() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let pn = try Self.archiveFolder("pn")
            let settings = try Self.tempFolder("settings")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, pn, settings, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeInput(in: input)
            var environment = InboxAgentCommandLine.Environment()
            environment.configureRules = { "seeded" }
            environment.isolation = nil
            environment.makeService = { Self.makeService() }
            environment.settingsStore = LibrarySettingsStore(settingsURL: settings.appending(path: "library_settings.json"))
            var stored = environment.settingsStore.load()
            stored.archiveRootsByPrefix = ["PN": pn.path]
            try environment.settingsStore.save(stored)
            let arguments = ["SpinLab", "--inbox-agent", "preview", "--input", input.path, "--library", scenario.root.path]

            let output = try #require(try InboxAgentCommandLine.run(command: "preview", arguments: arguments, environment: environment).output)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let plan = try decoder.decode(InboxAgentPreview.self, from: Data(output.utf8))
            #expect(plan.measurements.first { $0.analysisInput == Self.inLibrary }?.personalArchive.plan == "copy")
            #expect(plan.measurements.first { $0.analysisInput == Self.otherPrefix }?.personalArchive.plan == "noArchiveRoot")
        }
    }

    @Test("the settings keep the list, read a file without it, and refuse folders that overlap the Library")
    func settingsList() throws {
        let settings = try Self.tempFolder("settings")
        let folder = try Self.tempFolder("folder")
        let library = try Self.tempFolder("library")
        defer { [settings, folder, library].forEach { try? FileManager.default.removeItem(at: $0) } }
        let store = LibrarySettingsStore(settingsURL: settings.appending(path: "library_settings.json"))
        var current = store.load()
        current.rootPath = library.path
        guard case let .success(updated) = ArchiveRootSettings.setting(folder, for: " sro ", in: current, isolation: nil) else {
            Issue.record("a valid folder was refused")
            return
        }
        try store.save(updated)
        #expect(LibrarySettingsStore(settingsURL: store.settingsURL).load().archiveRootsByPrefix == ["SRO": folder.path])
        #expect(ArchiveRootSettings.entries(store.load()).map(\.prefix) == ["SRO"])
        #expect(ArchiveRootSettings.removing("sro", from: updated).archiveRootsByPrefix == nil)

        #expect(ArchiveRootSettings.setting(library, for: "PN", in: current, isolation: nil) == .failure(.libraryOverlap))
        #expect(ArchiveRootSettings.setting(library.appending(path: "inside"), for: "PN", in: current, isolation: nil) == .failure(.notAFolder))
        #expect(ArchiveRootSettings.setting(folder, for: "  ", in: current, isolation: nil) == .failure(.emptyPrefix))

        // A settings file written before the list existed still reads.
        let old = settings.appending(path: "old.json")
        try Data(#"{"allowedBatchPrefixes":["PN"]}"#.utf8).write(to: old)
        #expect(LibrarySettingsStore(settingsURL: old).load().archiveRootsByPrefix == nil)
        #expect(LibrarySettingsStore(settingsURL: old).load().allowedBatchPrefixes == ["PN"])
    }

    @Test("archive-folders list, set and remove read and write the settings with the same checks as the settings screen")
    @MainActor func archiveFoldersCommand() throws {
        let settings = try Self.tempFolder("settings")
        let folder = try Self.tempFolder("folder")
        let library = try Self.tempFolder("library")
        defer { [settings, folder, library].forEach { try? FileManager.default.removeItem(at: $0) } }
        var environment = InboxAgentCommandLine.Environment()
        environment.isolation = nil
        environment.settingsStore = LibrarySettingsStore(settingsURL: settings.appending(path: "library_settings.json"))
        var current = environment.settingsStore.load()
        current.rootPath = library.path
        try environment.settingsStore.save(current)

        func run(_ words: [String]) throws -> (report: [String: Any], exit: Int32) {
            let outcome = try InboxAgentCommandLine.run(
                command: "archive-folders", arguments: ["SpinLab", "--inbox-agent", "archive-folders"] + words, environment: environment)
            let object = try JSONSerialization.jsonObject(with: Data(try #require(outcome.output).utf8)) as? [String: Any]
            return (try #require(object), outcome.exitCode)
        }
        func listed(_ report: [String: Any]) -> [String] { (report["folders"] as? [[String: Any]] ?? []).map { "\($0["prefix"]!)=\($0["path"]!)" } }

        #expect(listed(try run(["list"]).report).isEmpty)
        let set = try run(["set", "--prefix", " sro ", "--folder", folder.path])
        #expect(set.exit == 0 && listed(set.report) == ["SRO=\(folder.path)"])
        // What the settings screen reads is the saved file.
        #expect(ArchiveRootSettings.entries(LibrarySettingsStore(settingsURL: environment.settingsStore.settingsURL).load()).map(\.path) == [folder.path])
        let refused = try run(["set", "--prefix", "PN", "--folder", library.path])
        #expect(refused.exit == 3 && refused.report["state"] as? String == "refused" && listed(refused.report) == ["SRO=\(folder.path)"])
        #expect(try run(["set", "--prefix", "PN", "--folder", library.appending(path: "none").path]).exit == 3)
        // Both edits are valid. Deny the final atomic write to an existing settings file.
        let url = environment.settingsStore.settingsURL
        let feature = LibraryFeatureStore(librarySettingsStore: environment.settingsStore)
        var editor = ArchiveFoldersSettingsGroup.Editor()
        editor.newPrefix = "SRO"
        let original = try Data(contentsOf: url)
        let replace = ["set", "--prefix", "SRO", "--folder", settings.path]
        let remove = ["remove", "--prefix", "sro"]
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: settings.path)
        do {
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: settings.path) }
            editor.set(settings, for: "SRO", in: feature)
            #expect(editor.message?.hasPrefix("Could not save Library settings: ") == true)
            #expect(editor.newPrefix == "SRO")
            #expect(feature.librarySettings.archiveRootsByPrefix == ["SRO": folder.path])
            #expect(try Data(contentsOf: url) == original)
            var removal = ArchiveFoldersSettingsGroup.Editor()
            removal.remove("SRO", from: feature)
            #expect(removal.message?.hasPrefix("Could not save Library settings: ") == true)
            #expect(feature.librarySettings.archiveRootsByPrefix == ["SRO": folder.path])
            #expect(try Data(contentsOf: url) == original)

            var presented: AppError?
            feature.onPresentError = { error, _ in presented = error }
            feature.updateLibraryBackupPath(to: settings)
            #expect(presented?.localizedDescription.hasPrefix("Could not save Library settings: ") == true)
            #expect(feature.librarySettings.backupPath == nil)
            for edit in [replace, remove] {
                let failed = try run(edit)
                #expect(failed.exit == 3)
                #expect(failed.report["state"] as? String == "refused")
                #expect((failed.report["refusal"] as? String)?.hasPrefix("Could not save Library settings: ") == true)
                #expect(listed(failed.report) == ["SRO=\(folder.path)"])
                #expect(try Data(contentsOf: url) == original)
                #expect(LibrarySettingsStore(settingsURL: url).load().archiveRootsByPrefix == ["SRO": folder.path])
            }
        }
        editor.set(settings, for: "SRO", in: feature)
        #expect(editor.message == nil && editor.newPrefix.isEmpty)
        #expect(feature.librarySettings.archiveRootsByPrefix == ["SRO": settings.path])
        #expect(LibrarySettingsStore(settingsURL: url).load().archiveRootsByPrefix == ["SRO": settings.path])
        editor.remove("SRO", from: feature)
        #expect(editor.message == nil && feature.librarySettings.archiveRootsByPrefix == nil)
        #expect(LibrarySettingsStore(settingsURL: url).load().archiveRootsByPrefix == nil)

        let replaced = try run(replace)
        #expect(replaced.exit == 0 && listed(replaced.report) == ["SRO=\(settings.path)"])
        #expect(LibrarySettingsStore(settingsURL: url).load().archiveRootsByPrefix == ["SRO": settings.path])
        let removed = try run(remove)
        #expect(removed.exit == 0 && listed(removed.report).isEmpty)
        #expect(LibrarySettingsStore(settingsURL: environment.settingsStore.settingsURL).load().archiveRootsByPrefix == nil)
    }
}
