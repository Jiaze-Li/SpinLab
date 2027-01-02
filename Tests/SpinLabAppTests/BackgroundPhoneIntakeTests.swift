import CryptoKit
import Darwin
import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// The background phone collector (`SpinLab --background-intake run`): it collects only while the app does not
/// hold the Library, writes through the app's own intake entry, publishes after anything was applied, and the
/// app waits for its short hold of the lease instead of opening read-only.
@Suite("Background phone collection", .serialized, .isolatedWriteLease, .rulesGlobalState)
struct BackgroundPhoneIntakeTests {
    private actor OpsTransport: PhoneOperationTransport {
        var ops: [PhonePendingOperation]
        private(set) var fetches = 0
        init(_ ops: [PhonePendingOperation]) { self.ops = ops }

        func fetchOperations(statuses: [String]) async throws -> [PhonePendingOperation] {
            fetches += 1
            return ops.filter { statuses.contains($0.status) }
        }

        func ackOperation(operationId: String, status: PhoneOperationAckStatus, receipt: PhoneOperationReceipt?) async throws {
            if let index = ops.firstIndex(where: { $0.operationId == operationId }) {
                ops[index].status = status.rawValue
                ops[index].receipt = receipt
            }
        }

        func fetchAttachmentData(operationId: String) async throws -> Data {
            throw PhonePickupTransportError.unexpectedResponse("no photos in this test")
        }
    }

    private struct Token: PhoneAccessTokenProviding {
        func token() -> PhoneAccessToken? { PhoneAccessToken(clientId: "id", clientSecret: "secret") }
    }

    private final class Publisher: WebLibraryPublishingCapability, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        let exitCode: Int32
        init(exitCode: Int32 = 0) { self.exitCode = exitCode }
        var calls: Int { lock.lock(); defer { lock.unlock() }; return count }

        func publishWebLibrary(
            publishRootURL: URL, libraryRootURL: URL, webRepoURL: URL, approvedRemovals: String?,
            onOutput: @escaping @Sendable (WebLibraryPublishOutputKind, String) -> Void
        ) async throws -> Int32 {
            lock.lock(); count += 1; lock.unlock()
            onOutput(exitCode == 0 ? .stdout : .stderr, exitCode == 0 ? "[publish-web] Publishing" : "git push failed")
            return exitCode
        }
    }

    private struct Fixture {
        var rootURL: URL
        var webRepoURL: URL
        var statusURL: URL
        var libraryId: String
        var settingsStore: LibrarySettingsStore

        func cleanUp() {
            for url in [rootURL, webRepoURL, statusURL.deletingLastPathComponent()] { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func makeFixture() throws -> Fixture {
        let base = FileManager.default.temporaryDirectory.appending(path: "SpinLabBackgroundIntake-\(UUID().uuidString)", directoryHint: .isDirectory)
        let rootURL = base.appending(path: "Library", directoryHint: .isDirectory)
        let webRepoURL = base.appending(path: "Web", directoryHint: .isDirectory)
        let statusURL = base.appending(path: "State/background_intake.json")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: webRepoURL.appending(path: ".git"), withIntermediateDirectories: true)
        LibraryWriteLease.shared.acquire(rootURL: rootURL)
        let store = LibraryStore()
        store.ensureRoot(at: rootURL)
        let libraryId = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: store)
        LibraryWriteLease.shared.release()
        let settingsStore = LibrarySettingsStore(settingsURL: base.appending(path: "State/library_settings.json"))
        var settings = LibrarySettings.default
        settings.rootPath = rootURL.path
        settings.webLibraryRepoPath = webRepoURL.path
        try settingsStore.save(settings)
        return Fixture(rootURL: rootURL, webRepoURL: webRepoURL, statusURL: statusURL, libraryId: libraryId, settingsStore: settingsStore)
    }

    private func newSample(id: String, libraryId: String) -> PhonePendingOperation {
        var fields = NewSampleFields()
        fields.batch = "PN310"
        fields.growthMaterial = "SRO"
        fields.substrateMaterial = "STO"
        fields.substrateOrientation = "001"
        return PhonePendingOperation(
            operationId: id, kind: "newSample", schemaVersion: 1, targetLibraryId: libraryId, operationHash: "sha256:\(id)",
            status: "accepted", envelope: nil, growthEnvelope: nil, newSampleFields: fields, receipt: nil
        )
    }

    /// Whole seconds, as the record stores them.
    private static func wholeSecondNow() -> Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }

    private func environment(
        _ fixture: Fixture, ops: OpsTransport, publisher: Publisher, now: Date = BackgroundPhoneIntakeTests.wholeSecondNow()
    ) -> BackgroundPhoneIntake.Environment {
        var env = BackgroundPhoneIntake.Environment()
        env.configureRules = { "" }
        env.isolation = nil
        env.settingsStore = fixture.settingsStore
        env.tokenProvider = Token()
        env.makeOpsTransport = { _ in ops }
        env.choices = { NativeSampleSubstrateChoices(treatments: ["o"], materials: ["STO"], orientations: ["001"], defaultTreatment: "o") }
        env.growthRules = { .failure(AppError.validation("no Growth rules in this test")) }
        env.publisher = publisher
        env.publishRootURL = fixture.webRepoURL
        env.statusStore = BackgroundPhoneIntake.StatusStore(url: fixture.statusURL)
        env.publishStateStore = WebPublishStateStore(url: fixture.statusURL.deletingLastPathComponent().appending(path: "web_publish_state.json"))
        env.now = { now }
        return env
    }

    @Test("a waiting submission is saved through the app's intake entry, then the web page is published once")
    func collectsAndPublishes() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let op = newSample(id: "31111111-1111-4111-8111-111111111111", libraryId: fixture.libraryId)
        let ops = OpsTransport([op])
        let publisher = Publisher()

        let record = await BackgroundPhoneIntake.run(environment: environment(fixture, ops: ops, publisher: publisher))

        #expect(record.state == "collected")
        #expect(record.applied == 1)
        #expect(record.problems.isEmpty)
        #expect(await ops.ops.first?.status == "applied")
        let journal = try PhoneOpsJournal.load(rootURL: fixture.rootURL)
        #expect(journal.entries[op.operationId]?.status == "applied")
        #expect(publisher.calls == 1)
        #expect(record.lastPublishState == "pushed")
        #expect(record.publishOwed == false)
        #expect(LibraryWriteLease.shared.state == .none, "the lease is given back after the run")
        #expect(BackgroundPhoneIntake.StatusStore(url: fixture.statusURL).load() == record)
    }

    @Test("with nothing waiting it neither takes the Library nor publishes")
    func idleDoesNothing() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let publisher = Publisher()

        let record = await BackgroundPhoneIntake.run(environment: environment(fixture, ops: OpsTransport([]), publisher: publisher))

        #expect(record.state == "idle")
        #expect(publisher.calls == 0)
        #expect(!FileManager.default.fileExists(atPath: PhoneOpsJournal.fileURL(rootURL: fixture.rootURL).path))
    }

    @Test("while the app has the Library open the collector leaves everything to it")
    func appOpenLeavesItToTheApp() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let app = LibraryWriteLease(lockDirectory: LibraryWriteLease.shared.lockDirectory)
        #expect(app.acquire(rootURL: fixture.rootURL) == .writable)
        defer { app.release() }
        let ops = OpsTransport([newSample(id: "32222222-2222-4222-8222-222222222222", libraryId: fixture.libraryId)])
        let publisher = Publisher()

        let record = await BackgroundPhoneIntake.run(environment: environment(fixture, ops: ops, publisher: publisher))

        #expect(record.state == "appOpen")
        #expect(await ops.fetches == 0, "the queue is not even read")
        #expect(await ops.ops.first?.status == "accepted")
        #expect(publisher.calls == 0)
    }

    @Test("a failed publish stays owed and is tried again only after the retry delay")
    func failedPublishIsRetriedLater() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let start = Self.wholeSecondNow()
        let ops = OpsTransport([newSample(id: "33333333-3333-4333-8333-333333333333", libraryId: fixture.libraryId)])
        let failing = Publisher(exitCode: 1)

        let first = await BackgroundPhoneIntake.run(environment: environment(fixture, ops: ops, publisher: failing, now: start))
        #expect(first.applied == 1)
        #expect(first.lastPublishState == "failed")
        #expect(first.publishOwed)
        #expect(first.exitCode == 1)

        let soon = await BackgroundPhoneIntake.run(environment: environment(fixture, ops: ops, publisher: failing, now: start.addingTimeInterval(60)))
        #expect(soon.state == "idle")
        #expect(soon.lastPublishState == "waiting")
        #expect(failing.calls == 1)

        let working = Publisher()
        let later = await BackgroundPhoneIntake.run(environment: environment(fixture, ops: ops, publisher: working, now: start.addingTimeInterval(700)))
        #expect(working.calls == 1)
        #expect(later.lastPublishState == "pushed")
        #expect(later.publishOwed == false)
    }

    @Test("isolated test mode never reads the production queue")
    func isolatedModeRefuses() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let ops = OpsTransport([newSample(id: "34444444-4444-4444-8444-444444444444", libraryId: fixture.libraryId)])
        var env = environment(fixture, ops: ops, publisher: Publisher())
        env.isolation = IsolatedLaunch.Configuration(configDirectory: fixture.statusURL.deletingLastPathComponent(), libraryRoot: fixture.rootURL)

        let record = await BackgroundPhoneIntake.run(environment: env)

        #expect(record.state == "isolated")
        #expect(await ops.fetches == 0)
    }
}

/// The app waits for the collector's short hold of the lease, never for another app.
@Suite("Library lease: background holder", .serialized, .isolatedWriteLease)
struct LibraryWriteLeaseBackgroundHolderTests {
    private func makeTemp() throws -> (lib: URL, locks: URL) {
        let base = FileManager.default.temporaryDirectory.appending(path: "spinlab-bg-lease-\(UUID().uuidString)", directoryHint: .isDirectory)
        let lib = base.appending(path: "lib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        return (lib.resolvingSymlinksInPath(), base.appending(path: "locks", directoryHint: .isDirectory))
    }

    @Test("the app waits while the collector holds the Library, then opens it writable")
    func appWaitsForCollector() throws {
        let (lib, locks) = try makeTemp()
        defer { try? FileManager.default.removeItem(at: locks.deletingLastPathComponent()) }
        let collector = LibraryWriteLease(lockDirectory: locks)
        #expect(collector.acquire(rootURL: lib, as: .background) == .writable)
        let app = LibraryWriteLease(lockDirectory: locks)
        app.backgroundHolderWait = 10
        var waitTicks = 0
        app.waitSleep = { _ in
            waitTicks += 1
            if waitTicks == 2 {
                collector.release()
            }
        }
        #expect(app.acquire(rootURL: lib) == .writable)
        #expect(waitTicks == 2)
        app.release()
    }

    @Test("the app retries through an empty lock file while the holder is releasing or recording")
    func appRetriesThroughEmptyLockFile() throws {
        let (lib, locks) = try makeTemp()
        defer { try? FileManager.default.removeItem(at: locks.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: Data(LibraryWriteLease.canonicalPath(of: lib).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let lockPath = locks.appending(path: "library-\(digest.prefix(32)).lock").path
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        var closed = false
        defer { if !closed { close(fd) } }

        let app = LibraryWriteLease(lockDirectory: locks)
        app.backgroundHolderWait = 10
        var waitTicks = 0
        app.waitSleep = { _ in
            waitTicks += 1
            if waitTicks == 2 {
                flock(fd, LOCK_UN)
                close(fd)
                closed = true
            }
        }
        #expect(app.acquire(rootURL: lib) == .writable)
        #expect(waitTicks == 2)
        app.release()
    }

    @Test("a collector that keeps the Library past the wait leaves the app read-only, as before")
    func appGivesUpAfterTheWait() throws {
        let (lib, locks) = try makeTemp()
        defer { try? FileManager.default.removeItem(at: locks.deletingLastPathComponent()) }
        let collector = LibraryWriteLease(lockDirectory: locks)
        #expect(collector.acquire(rootURL: lib, as: .background) == .writable)
        defer { collector.release() }
        let app = LibraryWriteLease(lockDirectory: locks)
        app.backgroundHolderWait = 0.3
        #expect(app.acquire(rootURL: lib) == .readOnly(reason: LibraryWriteLease.readOnlyMessage))
    }

    @Test("another app holding the Library is not waited for, and the collector never waits")
    func noWaitForAnAppOrByTheCollector() throws {
        let (lib, locks) = try makeTemp()
        defer { try? FileManager.default.removeItem(at: locks.deletingLastPathComponent()) }
        let first = LibraryWriteLease(lockDirectory: locks)
        #expect(first.acquire(rootURL: lib) == .writable)
        defer { first.release() }
        // A wait here would hang the test (and fail it by the watchdog) rather than pass slowly.
        let second = LibraryWriteLease(lockDirectory: locks)
        second.backgroundHolderWait = 3600
        #expect(second.acquire(rootURL: lib) == .readOnly(reason: LibraryWriteLease.readOnlyMessage))
        let collector = LibraryWriteLease(lockDirectory: locks)
        collector.backgroundHolderWait = 3600
        #expect(collector.acquire(rootURL: lib, as: .background) == .readOnly(reason: LibraryWriteLease.readOnlyMessage))
    }
}

/// `scripts/background_intake.sh`, the agent that `build_desktop_app.sh` installs with the app: it points launchd
/// at the installed app's own executable, and uninstall removes it. `launchctl` is a stub here, so nothing is
/// registered on the machine running the tests.
@Suite("Background collector agent script", .serialized)
struct BackgroundIntakeAgentScriptTests {
    private let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "scripts/background_intake.sh")

    private func run(_ arguments: [String], home: URL, stubs: URL) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [script.path] + arguments
        process.environment = [
            "HOME": home.path, "PATH": "\(stubs.path):/usr/bin:/bin:/usr/sbin:/sbin",
            "SPINLAB_LAUNCH_AGENTS_DIR": home.appending(path: "LaunchAgents").path,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func plistValue(_ plist: URL, _ keyPath: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
        process.arguments = ["-extract", keyPath, "raw", "-o", "-", plist.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test("install points launchd at the app's own executable every minute; uninstall removes it")
    func installAndUninstall() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "spinlab-agent-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let stubs = home.appending(path: "stubs", directoryHint: .isDirectory)
        let app = home.appending(path: "Apps/SpinLab.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stubs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        let launchctlLog = home.appending(path: "launchctl.log")
        // The first bootstrap fails, as it does while the previous collector is still ending.
        let ended = home.appending(path: "previous-ended").path
        try """
        #!/bin/sh
        echo "$@" >> '\(launchctlLog.path)'
        if [ "$1" = bootstrap ] && [ ! -e '\(ended)' ]; then touch '\(ended)'; echo 'Bootstrap failed: 5' >&2; exit 5; fi

        """.write(to: stubs.appending(path: "launchctl"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stubs.appending(path: "launchctl").path)
        let plistText = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleExecutable</key><string>SpinLab</string></dict></plist>
        """
        try plistText.write(to: app.appending(path: "Contents/Info.plist"), atomically: true, encoding: .utf8)
        let executable = app.appending(path: "Contents/MacOS/SpinLab")
        try "#!/bin/sh\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let installed = try run(["install", app.path], home: home, stubs: stubs)
        #expect(installed.status == 0, "\(installed.output)")
        #expect(installed.output.contains("Background phone collection: on"), "\(installed.output)")
        let agent = home.appending(path: "LaunchAgents/com.spinlab.background-intake.plist")
        #expect(FileManager.default.fileExists(atPath: agent.path))
        #expect(try plistValue(agent, "ProgramArguments.0") == executable.path)
        #expect(try plistValue(agent, "ProgramArguments.1") == "--background-intake")
        #expect(try plistValue(agent, "ProgramArguments.2") == "run")
        #expect(try plistValue(agent, "StartInterval") == "60")
        let calls = try String(contentsOf: launchctlLog, encoding: .utf8)
        #expect(calls.contains("bootstrap gui/\(getuid()) \(agent.path)"))

        let removed = try run(["uninstall"], home: home, stubs: stubs)
        #expect(removed.status == 0, "\(removed.output)")
        #expect(!FileManager.default.fileExists(atPath: agent.path))
        #expect(try String(contentsOf: launchctlLog, encoding: .utf8).contains("bootout gui/\(getuid())/com.spinlab.background-intake"))
    }
}
