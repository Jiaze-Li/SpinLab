// Which words a command accepts and which Library a writing command works on (#1010), on synthetic folders only.
import Foundation
import SpinLabCore
import Testing
@testable import SpinLabApp

@Suite("Agent command words (#1010)", .rulesGlobalState)
struct InboxAgentCommandWordsTests {
    /// The Library chosen in the settings, a second one, and every place a command could write to, in one folder.
    private struct World {
        let base = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Words_\(UUID().uuidString)", directoryHint: .isDirectory)
        var chosen: URL { base.appending(path: "chosen", directoryHint: .isDirectory) }
        var other: URL { base.appending(path: "other", directoryHint: .isDirectory) }
        var folder: URL { base.appending(path: "folder", directoryHint: .isDirectory) }
        var file: URL { base.appending(path: "file.json") }
        var environment = InboxAgentCommandLine.Environment()

        init() throws {
            let store = LibraryStore()
            for root in [chosen, other] {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try store.initializeV2Library(at: root)
                _ = try AssetTestSupport.makeSample(store: store, root: root, batch: "ZZ1")
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: file)
            let base = base
            environment.configureRules = { "test" }
            environment.isolation = nil
            environment.settingsStore = LibrarySettingsStore(settingsURL: base.appending(path: "library_settings.json"), isolation: nil)
            environment.lease = LibraryWriteLease(lockDirectory: base.appending(path: "locks", directoryHint: .isDirectory))
            environment.topicSaveRequestsDirectory = base.appending(path: "requests", directoryHint: .isDirectory)
            environment.researchPublishDirectory = base.appending(path: "publish", directoryHint: .isDirectory)
            environment.publishRootURL = base
            var settings = environment.settingsStore.load()
            settings.rootPath = chosen.path
            try environment.settingsStore.save(settings)
        }

        /// `F` stands for a folder, `J` for a JSON file, `C` for the chosen Library `O` for the other one and `N` for none.
        func run(_ line: String) throws -> (output: String?, exitCode: Int32) {
            let words = line.split(separator: " ").map { ["F": folder.path, "J": file.path, "C": chosen.path, "O": other.path, "N": base.appending(path: "none").path][$0] ?? String($0) }
            let arguments = ["SpinLab", "--inbox-agent"] + words
            guard words[0] != "relay" else {
                var relay = MeasurementRelay(
                    lease: environment.lease, makeService: environment.makeService, workflowDefinitions: { [] }, configureRules: { "test" }
                )
                relay.store = .init(url: base.appending(path: "measurement_relay.json"))
                return try MeasurementRelayCommand.run(arguments: arguments, environment: environment, relay: relay)
            }
            return try InboxAgentCommandLine.run(command: words[0], arguments: arguments, environment: environment)
        }

        func refusal(_ line: String) -> String {
            do {
                _ = try run(line)
                return "accepted: \(line)"
            } catch { return error.localizedDescription }
        }

        /// Every file of the two Libraries, the settings and the records, with its bytes.
        func files() throws -> [String: Data] {
            var files: [String: Data] = [:]
            for case let path as String in FileManager.default.enumerator(atPath: base.path) ?? .init() where !path.hasPrefix("locks") {
                files[path] = (try? Data(contentsOf: base.appending(path: path))) ?? Data()
            }
            return files
        }

        func remove() { try? FileManager.default.removeItem(at: base) }
    }

    /// Every command that writes, complete but for `--library`.
    static let writes = [
        "apply --plan J --input F", "plot --result J", "raw-plots draw --all",
        "relay on --watch F", "relay off", "relay run --folder 20260102_run",
        "archive-folders set --prefix PN --folder F", "archive-folders remove --prefix PN",
        "topics save --draft J", "topics submit --draft J", "topics publish --topic t1",
        "topics publish-scope set --remote F --branch main --site https://example.org --audience me --topics all",
        "topics publish-scope clear", "topics publish-scope confirm-isolated",
        "growths convert --plan J", "new-samples create --plan J",
    ]
    static let reads = [
        "preview --input F", "samples", "raw-plots list", "relay status", "archive-folders list", "analyze list", "library query",
        "topics list", "topics publish-scope show", "growths check --plan J", "new-samples check --plan J",
    ]

    /// Runs every line in one world, which must stay byte for byte as it was.
    private func everyRefusal(_ lines: [String], _ check: (_ line: String, _ refusal: String) -> Void) throws {
        let world = try World(); defer { world.remove() }
        let before = try world.files()
        for line in lines {
            check(line, world.refusal(line))
            #expect(try world.files() == before, "\(line)")
        }
    }

    @Test("retired top-level run and trial commands cannot start imports or change records")
    func retiredImportCommands() throws {
        try everyRefusal(["run --input F --library C", "trial status", "trial reset --library C"]) { line, refusal in
            #expect(refusal.hasPrefix("Use --inbox-agent "), "\(line): \(refusal)")
        }
    }

    @Test("apply refuses the direct-deletion option before executing a valid plan")
    func refuseDirectDeletion() throws {
        let world = try World(); defer { world.remove() }
        let preview = try #require(try world.run("preview --input F --library C").output)
        try Data(preview.utf8).write(to: world.file)
        let apply = "apply --plan J --input F --library C"
        let before = try world.files()
        #expect(world.refusal("\(apply) --clean-input").contains("Unknown option --clean-input"))
        #expect(try world.files() == before)
        #expect(try world.run(apply).exitCode == 0)
    }

    @Test("a command that writes does not fall back to the chosen Library")
    func writeNeedsLibrary() throws {
        try everyRefusal(Self.writes) { line, refusal in
            #expect(refusal.contains(line.hasSuffix("confirm-isolated") ? "isolated launches only" : "needs --library <folder>"), "\(line): \(refusal)")
        }
    }

    @Test("a misspelled, joined, repeated, incomplete or unknown word stops the command",
          arguments: ["--libary O", "--library=O", "--Library O", "O", "--force", "-library O", "--library", "--library O --library O"])
    func everyWordIsChecked(_ extra: String) throws {
        try everyRefusal((Self.writes + Self.reads).map { "\($0) \(extra)" }) { line, refusal in
            #expect(refusal.contains("Usage: "), "\(line): \(refusal)")
        }
    }

    @Test("a Library that is not there is refused, never replaced by the chosen one")
    func missingLibraryFolder() throws {
        try everyRefusal(Self.writes.map { "\($0) --library N" }) { line, refusal in
            #expect(refusal.contains(line.contains("confirm-isolated") ? "isolated launches only" : "--library is not a folder"), "\(line): \(refusal)")
        }
    }

    @Test("the publish authorization of another Library is not cleared")
    func clearsOnlyItsOwnAuthorization() throws {
        let world = try World(); defer { world.remove() }
        for (name, root) in [("chosen", world.chosen), ("other", world.other)] {
            _ = try LibraryIdentityService.ensureLibraryId(rootURL: root, libraryStore: LibraryStore())
            #expect(try LibraryIdentityService.readLibraryId(rootURL: root) != nil, "\(name)")
        }
        let set = "topics publish-scope set --remote F --branch main --site https://example.org --audience me --topics all"
        #expect(try world.run("\(set) --library C").exitCode == 0)
        let before = try world.files()
        #expect(world.refusal("topics publish-scope clear --library O").contains("another Library"))
        #expect(world.refusal("topics publish-scope clear --library C --out C").contains("--out may not point into the Library"))
        #expect(try world.files() == before)
        #expect(try world.run("topics publish-scope clear --library C").output?.contains("cleared") == true)
    }

    @Test("a change of SpinLab's own records must name the Library SpinLab uses", arguments: [
        "archive-folders set --prefix PN --folder F", "archive-folders remove --prefix PN", "relay on --watch F", "relay off",
    ])
    func ownRecordsNameTheChosenLibrary(_ line: String) throws {
        let world = try World(); defer { world.remove() }
        let before = try world.files()
        #expect(world.refusal("\(line) --library O").contains("not the Library SpinLab uses"))
        #expect(try world.files() == before)
        _ = try world.run("\(line) --library C")
    }

    @Test("a command that only reads may still use the chosen Library")
    func readsUseTheChosenLibrary() throws {
        let world = try World(); defer { world.remove() }
        let before = try world.files()
        for line in ["samples", "raw-plots list", "relay status", "archive-folders list", "topics list", "topics publish-scope show"] {
            #expect(try world.run(line).exitCode == 0, "\(line)")
        }
        #expect(try world.files() == before)
    }
}
