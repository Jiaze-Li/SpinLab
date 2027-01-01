import Foundation
import os
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// The whole-site publish without a question asked (#850): a Library or Rules Book change made while SpinLab is
/// closed goes out once the changes stop, and only content that would disappear, or a broken export, waits for a
/// person. These run the real publish script, change check and git against a synthetic Library and a local bare
/// repository; only the export, the validator and the page check are stand-ins.
@MainActor
@Suite("Web publish by itself, with holds", .serialized, .isolatedWriteLease, .rulesGlobalState)
struct WebPublishHoldTests {
    private struct NoToken: PhoneAccessTokenProviding {
        func token() -> PhoneAccessToken? { nil }
    }

    /// What the stand-in export writes as `library.json`.
    private struct Site: Codable {
        struct Sample: Codable {
            var id: String
            var sampleUID: String
            var displayName: String
            var results: [String: [String: Double]]
        }
        struct Batch: Codable { var id: String }
        struct Growth: Codable {
            struct Record: Codable { var id: String; var batchId: String; var typeLabel: String }
            var growths: [Record]
        }
        var samples = [
            Sample(id: "PN1-a", sampleUID: "smp_1", displayName: "PN1 a", results: ["rdef_1": ["value": 1]]),
            Sample(id: "PN2-a", sampleUID: "smp_2", displayName: "PN2 a", results: [:]),
        ]
        var batches = [Batch(id: "PN1"), Batch(id: "PN2")]
        var growth = Growth(growths: [.init(id: "gr_1", batchId: "PN1", typeLabel: "PLD")])
    }

    private struct Fixture {
        let base: URL
        var library: URL { base.appending(path: "Library", directoryHint: .isDirectory) }
        var web: URL { base.appending(path: "Web", directoryHint: .isDirectory) }
        var remote: URL { base.appending(path: "remote.git", directoryHint: .isDirectory) }
        var publishRoot: URL { base.appending(path: "Publish", directoryHint: .isDirectory) }
        var stateStore: WebPublishStateStore { WebPublishStateStore(url: base.appending(path: "State/web_publish_state.json")) }
        var state: WebPublishState { stateStore.load(libraryRoot: library, webRepo: web) }
        /// 10:00 in Singapore, so notifications are not held back unless a test wants that.
        let start = Date(timeIntervalSince1970: 1_767_232_800)

        func cleanUp() { try? FileManager.default.removeItem(at: base) }

        func write(_ site: Site) throws {
            let data = try JSONEncoder().encode(site)
            try data.write(to: library.appending(path: "index/fixture-site.json"), options: .atomic)
        }

        @discardableResult
        func git(_ arguments: String..., in folder: URL) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", folder.path] + arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw AppError.state("git \(arguments) failed") }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var publishCount: Int { get throws { Int(try git("rev-list", "--count", "HEAD", in: remote)) ?? -1 } }
    }

    private func makeFixture() throws -> Fixture {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "SpinLabWebPublish-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fixture = Fixture(base: base)
        for folder in [fixture.library, fixture.web, fixture.remote, fixture.publishRoot.appending(path: "scripts")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        LibraryWriteLease.shared.acquire(rootURL: fixture.library)
        let store = LibraryStore()
        try store.initializeV2Library(at: fixture.library)
        _ = try LibraryIdentityService.ensureLibraryId(rootURL: fixture.library, libraryStore: store)
        LibraryWriteLease.shared.release()
        try fixture.write(Site())

        let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "scripts")
        for name in ["publish_web_library.sh", "check_web_library_changes.py"] {
            try fm.copyItem(at: scripts.appending(path: name), to: fixture.publishRoot.appending(path: "scripts/\(name)"))
        }
        try fm.copyItem(at: scripts.appending(path: "web_library_export"), to: fixture.publishRoot.appending(path: "scripts/web_library_export"))
        try """
        import os, pathlib, shutil, sys
        value = lambda flag: pathlib.Path(sys.argv[sys.argv.index(flag) + 1])
        data = value("--output-dir") / "data"
        data.mkdir(parents=True, exist_ok=True)
        shutil.copy(pathlib.Path(os.environ["SPINLAB_LIBRARY_ROOT"]) / "index/fixture-site.json", data / "library.json")
        """.write(to: fixture.publishRoot.appending(path: "scripts/export_static_library.py"), atomically: true, encoding: .utf8)
        // Fails while a file named invalid lies in the Library.
        try """
        import os, sys
        sys.exit("the data is not valid" if os.path.exists(os.path.join(os.environ["SPINLAB_LIBRARY_ROOT"], "invalid")) else 0)
        """.write(to: fixture.publishRoot.appending(path: "scripts/validate_web_library.py"), atomically: true, encoding: .utf8)
        try "".write(to: fixture.publishRoot.appending(path: "scripts/check_web_library_page.py"), atomically: true, encoding: .utf8)

        try fixture.git("init", "--bare", "-b", "main", in: fixture.remote)
        try fixture.git("init", "-b", "main", in: fixture.web)
        try fixture.git("config", "user.name", "t", in: fixture.web)
        try fixture.git("config", "user.email", "t@example.com", in: fixture.web)
        try fixture.git("commit", "--allow-empty", "-m", "init", in: fixture.web)
        try fixture.git("remote", "add", "origin", fixture.remote.path, in: fixture.web)
        try fixture.git("push", "-u", "origin", "main", in: fixture.web)
        return fixture
    }

    private final class Notices: Sendable {
        private let sent = OSAllocatedUnfairLock(initialState: [String]())
        var all: [String] { sent.withLock { $0 } }
        func add(_ text: String) { sent.withLock { $0.append(text) } }
    }

    private func environment(_ fixture: Fixture, at seconds: TimeInterval, notices: Notices = Notices()) throws -> BackgroundPhoneIntake.Environment {
        let settingsStore = LibrarySettingsStore(settingsURL: fixture.base.appending(path: "State/library_settings.json"))
        var settings = LibrarySettings.default
        settings.rootPath = fixture.library.path
        settings.webLibraryRepoPath = fixture.web.path
        try settingsStore.save(settings)
        var env = BackgroundPhoneIntake.Environment()
        env.configureRules = { "" }
        env.isolation = nil
        env.settingsStore = settingsStore
        env.tokenProvider = NoToken()
        env.publisher = WebLibraryPublishService(
            isolation: nil,
            exportSnapshot: false,
            workDirectory: fixture.base.appending(path: "State/research-publish/work", directoryHint: .isDirectory)
        )
        env.publishRootURL = fixture.publishRoot
        env.researchPublishDirectory = fixture.base.appending(path: "State/research-publish")
        env.statusStore = .init(url: fixture.base.appending(path: "State/background_intake.json"))
        env.publishStateStore = fixture.stateStore
        env.holdNotifier = WebPublishHoldNotifier(post: { title, body in notices.add("\(title)\n\(body)"); return true })
        env.now = { fixture.start.addingTimeInterval(seconds) }
        return env
    }

    @discardableResult
    private func backgroundRun(_ fixture: Fixture, at seconds: TimeInterval, notices: Notices = Notices()) async throws -> BackgroundPhoneIntake.Record {
        await BackgroundPhoneIntake.run(environment: try environment(fixture, at: seconds, notices: notices))
    }

    /// The first publish, with everything on the page.
    private func publishFirst(_ fixture: Fixture) async throws {
        try await backgroundRun(fixture, at: 0)
        let record = try await backgroundRun(fixture, at: 60)
        #expect(record.lastPublishState == "pushed", "\(record)")
        #expect(try fixture.publishCount == 2)
    }

    @Test("a change made while SpinLab is closed is published without a phone token, once, and no change publishes nothing")
    func changeWhileClosed() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        try await publishFirst(fixture)
        let quiet = try await backgroundRun(fixture, at: 180)
        #expect(quiet.changeSeen == nil)
        #expect(quiet.lastPublishAt == fixture.start.addingTimeInterval(60), "nothing changed, so nothing ran")

        var site = Site()
        site.samples[0].displayName = "PN1 renamed"
        try fixture.write(site)
        let seen = try await backgroundRun(fixture, at: 240)
        #expect(seen.changeSeen != nil)
        #expect(try fixture.publishCount == 2, "it waits for the changes to stop")
        let published = try await backgroundRun(fixture, at: 300)
        #expect(published.lastPublishState == "pushed")
        #expect(try fixture.publishCount == 3)
        #expect(try fixture.git("show", "HEAD:public/data/library.json", in: fixture.remote).contains("PN1 renamed"))
        try await backgroundRun(fixture, at: 360)
        try await backgroundRun(fixture, at: 420)
        #expect(try fixture.publishCount == 3)
    }

    @Test("a burst of changes becomes one publish, after the last one")
    func burstIsOnePublish() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        try await publishFirst(fixture)
        var site = Site()
        for step in 1...4 {
            site.samples[0].displayName = "PN1 step \(step)"
            try fixture.write(site)
            try await backgroundRun(fixture, at: 120 + 60 * Double(step))
            #expect(try fixture.publishCount == 2)
        }
        try await backgroundRun(fixture, at: 420)
        #expect(try fixture.publishCount == 3)
        #expect(try fixture.git("show", "HEAD:public/data/library.json", in: fixture.remote).contains("PN1 step 4"))
    }

    @Test("raw files, logs, research topics, plan edits and the publish's own file are not a change; a Rules Book file is")
    func whatCountsAsAChange() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let book = fixture.base.appending(path: "Rules", directoryHint: .isDirectory)
        func add(_ path: String, in folder: URL) throws {
            let url = folder.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        try add("filename_tokenization.json", in: book)
        let before = try WebLibraryChangeStamp.current(libraryRoot: fixture.library, rulesBook: book)
        for path in ["storage/src_1/raw.dat", "Logs/today.log", "records/research/topic/update.json", "records/research-plan/1-abc.md", "index/growth_projection.json", "_spinlab/library.sqlite-shm", "_spinlab/raw_plots/images/smp_1/src_1/1-1-x.png", "_spinlab/raw_plots/curves/smp_1/src_1.json"] {
            try add(path, in: fixture.library)
        }
        #expect(try WebLibraryChangeStamp.current(libraryRoot: fixture.library, rulesBook: book) == before)
        // The phone journal: a plan edit is not a change of the site, any other operation is.
        LibraryWriteLease.shared.acquire(rootURL: fixture.library)
        defer { LibraryWriteLease.shared.release() }
        func record(_ kind: String) throws {
            try PhoneOpsJournal.recordOutcome(rootURL: fixture.library, entry: .init(
                operationId: "op-\(kind)", operationHash: "sha256:0", kind: kind, status: "applied", recordedAt: "2026-01-01T00:00:00Z"
            ), libraryStore: LibraryStore())
        }
        try record("researchPlanSet")
        #expect(try WebLibraryChangeStamp.current(libraryRoot: fixture.library, rulesBook: book) == before)
        try record("noteSet")
        let withNote = try WebLibraryChangeStamp.current(libraryRoot: fixture.library, rulesBook: book)
        #expect(withNote != before)
        try add("records/samples/smp_1/sample.json", in: fixture.library)
        let withSample = try WebLibraryChangeStamp.current(libraryRoot: fixture.library, rulesBook: book)
        #expect(withSample != withNote)
        try add("library_import_rules.json", in: book)
        #expect(try WebLibraryChangeStamp.current(libraryRoot: fixture.library, rulesBook: book) != withSample)
    }

    @Test("a published Sample, Batch, result or Growth record that would disappear is held, told once and not tried again",
          arguments: ["Samples", "Batches", "Results", "Growth records"])
    func disappearingContentIsHeld(kind: String) async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        try await publishFirst(fixture)
        var site = Site()
        let name: String
        switch kind {
        case "Samples": site.samples.removeLast(); name = "PN2 a"
        case "Batches": site.batches.removeLast(); name = "PN2"
        case "Results": site.samples[0].results = [:]; name = "PN1 a: rdef_1"
        default: site.growth.growths = []; name = "PN1 PLD"
        }
        try fixture.write(site)
        let notices = Notices()
        try await backgroundRun(fixture, at: 120, notices: notices)
        let held = try await backgroundRun(fixture, at: 180, notices: notices)
        #expect(held.lastPublishState == "held")
        #expect(held.exitCode == 0)
        let hold = try #require(fixture.state.hold)
        #expect(hold.kind == .removals)
        #expect(hold.removals?.groups.map(\.label) == [kind])
        #expect(hold.removals?.groups.first?.names == [name])
        #expect(try fixture.publishCount == 2)

        for minute in 4...8 { try await backgroundRun(fixture, at: 60 * Double(minute), notices: notices) }
        #expect(notices.all.count == 1)
        #expect(notices.all.first?.contains(kind) == true)
        #expect(fixture.stateStore.load(libraryRoot: fixture.library, webRepo: fixture.web).hold?.heldAt == hold.heldAt)

        // Restored: the update goes out by itself and nothing waits any more.
        try fixture.write(Site())
        try await backgroundRun(fixture, at: 600, notices: notices)
        try await backgroundRun(fixture, at: 660, notices: notices)
        #expect(fixture.state.hold == nil)
    }

    @Test("a held update whose content changes again is checked again: another set of removals is held and told anew")
    func otherRemovalsAreHeldAndToldAgain() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        try await publishFirst(fixture)
        let notices = Notices()
        var site = Site()
        site.samples.removeLast()
        try fixture.write(site)
        for seconds in [120.0, 180, 240] { try await backgroundRun(fixture, at: seconds, notices: notices) }
        let first = try #require(fixture.state.hold)
        #expect(notices.all.count == 1)

        site.growth.growths = []
        try fixture.write(site)
        for seconds in [300.0, 360, 420] { try await backgroundRun(fixture, at: seconds, notices: notices) }
        let second = try #require(fixture.state.hold)
        #expect(second.stamp != first.stamp)
        #expect(second.removals?.groups.map(\.label) == ["Samples", "Growth records"])
        #expect(notices.all.count == 2)

        // Both are back and something else changed: it goes out.
        site = Site()
        site.samples[0].displayName = "renamed"
        try fixture.write(site)
        for seconds in [480.0, 540] { try await backgroundRun(fixture, at: seconds, notices: notices) }
        #expect(fixture.state.hold == nil)
        #expect(try fixture.publishCount == 3)
        #expect(notices.all.count == 2)
    }

    private func makeStore(_ fixture: Fixture) -> PublishFeatureStore {
        let store = PublishFeatureStore(
            publisher: WebLibraryPublishService(
                isolation: nil,
                exportSnapshot: false,
                workDirectory: fixture.base.appending(path: "State/research-publish/work", directoryHint: .isDirectory)
            ),
            publishRootURL: fixture.publishRoot
        )
        store.publishStateURL = fixture.stateStore.url
        store.selectedLibraryRootPath = { fixture.library.path }
        store.selectedWebRepoPath = { fixture.web.path }
        return store
    }

    private func finished(_ store: PublishFeatureStore) async throws {
        for _ in 0..<600 where store.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!store.isRunning)
    }

    @Test("the open app holds the same way, shows what is held, and publish anyway lets exactly that through")
    func openAppHoldsAndPublishAnyway() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        try await publishFirst(fixture)
        var site = Site()
        site.samples.removeLast()
        try fixture.write(site)

        let store = makeStore(fixture)
        store.publishWebLibrary(trigger: .automatic)
        try await finished(store)
        #expect(store.outcome == .held(try #require(store.hold?.removals)))
        #expect(store.hold?.removals?.samples == ["PN2 a"])
        #expect(try fixture.publishCount == 2)

        // More disappears before the person answers: what they agreed to is not what would go out, so it is held again.
        site.growth.growths = []
        try fixture.write(site)
        store.publishAnyway()
        try await finished(store)
        #expect(store.hold?.removals?.growths == ["PN1 PLD"])
        #expect(try fixture.publishCount == 2)

        // A new window reads the same hold from the shared record.
        let reopened = makeStore(fixture)
        reopened.refreshHold()
        #expect(reopened.hold == store.hold)
        reopened.publishAnyway()
        try await finished(reopened)
        #expect(reopened.outcome == .pushedToRemote)
        #expect(reopened.hold == nil)
        #expect(try fixture.publishCount == 3)
        // The background run sees that the app published this content.
        try await backgroundRun(fixture, at: 1200)
        try await backgroundRun(fixture, at: 1260)
        #expect(try fixture.publishCount == 3)
    }

    @Test("a failed validation is reported the same way and goes away with the next good publish")
    func failedValidationIsReported() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        try await publishFirst(fixture)
        let marker = fixture.library.appending(path: "invalid")
        try Data().write(to: marker)
        let notices = Notices()
        try await backgroundRun(fixture, at: 120, notices: notices)
        let failed = try await backgroundRun(fixture, at: 180, notices: notices)
        #expect(failed.lastPublishState == "failed")
        #expect(fixture.state.hold?.kind == .validate)
        #expect(fixture.state.hold?.summary == "the data is not valid")
        try await backgroundRun(fixture, at: 240, notices: notices)
        try await backgroundRun(fixture, at: 900, notices: notices)
        try await backgroundRun(fixture, at: 960, notices: notices)
        #expect(notices.all.count == 1, "the same problem is told once")
        #expect(try fixture.publishCount == 2)

        try FileManager.default.removeItem(at: marker)
        try await backgroundRun(fixture, at: 1800, notices: notices)
        try await backgroundRun(fixture, at: 1860, notices: notices)
        #expect(fixture.state.hold == nil)
    }

    @Test("a conflict in the web repository is told; a lost connection is tried again, and told only when it lasts a day")
    func conflictAndLostConnection() async throws {
        func resolve(_ line: String) -> PublishOutcome {
            PublishOutcomeResolver.resolve(exitCode: 1, outputLines: [
                .init(kind: .stdout, line: "[publish-web] Publishing changes from public/..."), .init(kind: .stdout, line: "[publish-web] \(line)"),
            ])
        }
        let conflict = resolve("Conflict: an unfinished merge is waiting.")
        #expect(conflict == .failed(stage: .conflict, summary: "an unfinished merge is waiting."))
        #expect(WebPublishHold(outcome: conflict, stamp: "s", now: Date())?.kind == .conflict)

        for line in ["Push was rejected 3 times; the snapshot is committed here and will be pushed by the next publish.",
                     "The remote cannot be reached; the snapshot is committed here and will be pushed by the next publish."] {
            #expect(WebPublishHold(outcome: resolve(line), stamp: "s", now: Date())?.kind == .publish)
        }

        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        try await publishFirst(fixture)
        let published = try fixture.publishCount
        let away = fixture.base.appending(path: "away.git")
        try FileManager.default.moveItem(at: fixture.remote, to: away)
        var site = Site()
        site.samples[0].displayName = "renamed"
        try fixture.write(site)
        let notices = Notices()
        let day: TimeInterval = 24 * 3600
        for seconds in [120, 180, 900, day] { try await backgroundRun(fixture, at: seconds, notices: notices) }
        #expect(fixture.state.hold?.kind == .publish)
        #expect(notices.all.isEmpty)
        for seconds in [day + 1200, day + 2400] { try await backgroundRun(fixture, at: seconds, notices: notices) }
        #expect(notices.all.count == 1)

        try FileManager.default.moveItem(at: away, to: fixture.remote)
        try await backgroundRun(fixture, at: day + 3600, notices: notices)
        #expect(fixture.state.hold == nil)
        #expect(try fixture.publishCount == published + 1)
    }

    @Test("a page check that ran out of time is a stopped check, not removed content, and is told once although its load figure changes")
    func unfinishedPageCheck() throws {
        func hold(load: Int) throws -> WebPublishHold {
            let outcome = PublishOutcomeResolver.resolve(exitCode: 4, outputLines: [
                .init(kind: .stdout, line: "[publish-web] Checking the exported page in a headless browser..."),
                .init(kind: .stderr, line: "NOT VERIFIED: Chrome did not finish (load average \(load) on 10 cores)."),
                .init(kind: .stdout, line: "[publish-web] Page check not completed; nothing was committed or pushed."),
            ])
            return try #require(WebPublishHold(outcome: outcome, stamp: "s", now: Date()))
        }
        let first = try hold(load: 40)
        #expect(first.kind == .check)
        #expect(first.summary.hasPrefix("NOT VERIFIED"))
        #expect(try first.isSameProblem(as: hold(load: 55)))
    }

    @Test("notifications stay silent from 22:30 to 07:00 in Singapore and come after that; one that cannot be shown stays due")
    func quietHours() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        // fixture.start is 10:00 in Singapore.
        func at(_ hours: Double) -> Date { fixture.start.addingTimeInterval((hours - 10) * 3600) }
        #expect(!WebPublishHoldNotifier.isQuiet(at(22.49)))
        #expect(WebPublishHoldNotifier.isQuiet(at(22.5)))
        #expect(WebPublishHoldNotifier.isQuiet(at(24)))
        #expect(WebPublishHoldNotifier.isQuiet(at(30.99)))
        #expect(!WebPublishHoldNotifier.isQuiet(at(31)))

        var state = fixture.state
        state.hold = WebPublishHold(outcome: .failed(stage: .check, summary: "x"), stamp: "s", now: at(23))
        try fixture.stateStore.save(state)
        let notices = Notices()
        let refused = WebPublishHoldNotifier(post: { _, _ in notices.add("refused"); return false })
        let working = WebPublishHoldNotifier(post: { title, _ in notices.add(title); return true })
        func tell(_ notifier: WebPublishHoldNotifier, _ hours: Double) async {
            await notifier.notifyIfDue(libraryRoot: fixture.library, webRepo: fixture.web, stateStore: fixture.stateStore, now: at(hours))
        }
        await tell(working, 23.5)
        #expect(notices.all.isEmpty)
        await tell(refused, 31)
        #expect(fixture.state.hold?.notifiedAt == nil)
        await tell(working, 31.1)
        await tell(working, 31.2)
        #expect(notices.all.count == 2)
        #expect(fixture.state.hold?.notifiedAt != nil)
    }
}
