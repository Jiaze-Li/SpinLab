import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// #666 part E: file-based handoff when SpinLab holds the Library open.
@Suite("Research topics: open-app save queue")
struct ResearchTopicSaveQueueTests {
    /// The pretend app runs on its own thread, so it never waits for a thread of the cooperative pool: in a full parallel run
    /// that wait made it miss the 2 s claim time (#700).
    final class PretendApp: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
        func cancel() { lock.lock(); stopped = true; lock.unlock() }

        init(_ body: @escaping @Sendable (PretendApp) -> Void) {
            let thread = Thread { body(self) }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "SpinLab_TopicQueue_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Once the app has claimed a request the command waits for its answer past the claim timeout; the app looks about once a second")
    func claimedRequestIsWaitedFor() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let requestsDir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: requestsDir) }
        #expect(ResearchTopicSaveQueue.appPollInterval == .seconds(1))
        #expect(ResearchTopicSaveQueue.staleMaxAge > ResearchTopicSaveQueue.defaultProcessingLimit)

        // A slow "app": it claims (processing-…) within the claim timeout and answers only after that timeout is over.
        let appTask = PretendApp { app in
            let fm = FileManager.default
            while !app.isCancelled {
                if let name = (try? fm.contentsOfDirectory(atPath: requestsDir.path))?.first(where: { $0.hasPrefix("pending-") }) {
                    let id = String(name.dropFirst("pending-".count))
                    try? fm.moveItem(at: requestsDir.appending(path: name), to: requestsDir.appending(path: "processing-\(id)"))
                    Thread.sleep(forTimeInterval: 2.4)
                    let answer = ResearchSaveResult(state: "saved", topicID: "top_x", updateID: "upd_x", writer: "app")
                    // Whole at once, as the app does: the command drops an answer that it can only read in part.
                    try? ResearchTopicStore.makeEncoder().encode(answer).write(to: requestsDir.appending(path: "done-\(id).json"), options: .atomic)
                    return
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        defer { appTask.cancel() }
        let result = try ResearchTopicSaveQueue.submitAndWait(
            draft: f.week1(), figuresFolder: nil, libraryRoot: f.root, requestsDirectory: requestsDir,
            timeout: 2, processingLimit: 20, pollInterval: 0.02
        )
        #expect(result.state == "saved" && result.writer == "app", "\(result)")
        // The app answers 2.4 s after the claim, past the 2 s claim timeout: a saved result is the proof that the command kept waiting.

        // A claimed request that never answers ends as noAnswer that says it was claimed, not as a withdrawn one.
        let stuck = PretendApp { app in
            let fm = FileManager.default
            while !app.isCancelled {
                if let name = (try? fm.contentsOfDirectory(atPath: requestsDir.path))?.first(where: { $0.hasPrefix("pending-") }) {
                    try? fm.moveItem(at: requestsDir.appending(path: name), to: requestsDir.appending(path: "processing-\(name.dropFirst("pending-".count))"))
                    return
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        defer { stuck.cancel() }
        let unanswered = try ResearchTopicSaveQueue.submitAndWait(
            draft: f.week1(), figuresFolder: nil, libraryRoot: f.root, requestsDirectory: requestsDir,
            timeout: 2, processingLimit: 0.5, pollInterval: 0.02
        )
        #expect(unanswered.state == "noAnswer" && unanswered.problems.joined().contains("claimed"), "\(unanswered)")
    }

    @Test("Open app saves handed-over draft and figures, repeats as alreadyStored, and cleans up queue files")
    func handoffSavedRefusedAndRepeated() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let requestsDir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: requestsDir) }
        let figures = try f.figureFolder(sampleUID: f.uids[0], datasetID: f.datasetIDs[0])
        defer { try? FileManager.default.removeItem(at: figures) }

        let draftURL = requestsDir.deletingLastPathComponent().appending(path: "draft-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: draftURL) }
        try ResearchTopicStore.makeEncoder().encode(f.week1()).write(to: draftURL)

        let cliLease = LibraryWriteLease(lockDirectory: f.leaseDirectory)
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.lease = cliLease
        environment.topicSaveRequestsDirectory = requestsDir
        environment.topicSaveWaitTimeout = 3.0

        // Simulate the open app polling in the background while holding `f.lease`.
        let assets = LibraryAssetService(libraryStore: LibraryStore())
        let appTask = PretendApp { app in
            while !app.isCancelled {
                _ = ResearchTopicSaveQueue.processNext(requestsDirectory: requestsDir, lease: f.lease, assets: assets, filling: ResearchEvidenceStandIn())
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
        defer { appTask.cancel() }

        let savedOut = try InboxAgentCommandLine.run(
            command: "topics",
            arguments: ["SpinLab", "--inbox-agent", "topics", "save", "--draft", draftURL.path, "--figures", figures.path, "--library", f.root.path],
            environment: environment
        )
        #expect(savedOut.exitCode == 0)
        let saved = try JSONDecoder().decode(ResearchSaveResult.self, from: Data(try #require(savedOut.output).utf8))
        #expect(saved.state == "saved" && saved.writer == "app" && saved.topicCreated)
        #expect(saved.written.contains { $0.hasSuffix("/figures/fig_1.png") })

        // Repeat returns alreadyStored.
        let againOut = try InboxAgentCommandLine.run(
            command: "topics",
            arguments: ["SpinLab", "--inbox-agent", "topics", "save", "--draft", draftURL.path, "--figures", figures.path, "--library", f.root.path],
            environment: environment
        )
        #expect(againOut.exitCode == 0)
        let again = try JSONDecoder().decode(ResearchSaveResult.self, from: Data(try #require(againOut.output).utf8))
        #expect(again.state == "alreadyStored" && again.writer == "app" && again.updateID == saved.updateID)

        // Refused draft returns refused with problems and writes nothing.
        var bad = f.week1()
        bad.evidence[0].datasets[0].revision = 99
        try ResearchTopicStore.makeEncoder().encode(bad).write(to: draftURL)
        let refusedOut = try InboxAgentCommandLine.run(
            command: "topics",
            arguments: ["SpinLab", "--inbox-agent", "topics", "save", "--draft", draftURL.path, "--library", f.root.path],
            environment: environment
        )
        #expect(refusedOut.exitCode == 3)
        let refused = try JSONDecoder().decode(ResearchSaveResult.self, from: Data(try #require(refusedOut.output).utf8))
        #expect(refused.state == "refused" && refused.writer == nil && !refused.problems.isEmpty)

        // Queue folder is clean after handoffs finish.
        let remaining = try FileManager.default.contentsOfDirectory(atPath: requestsDir.path)
        #expect(remaining.isEmpty)
    }

    @Test("Withdrawn request is never carried out later; app ignores requests for other or read-only Libraries")
    func withdrawnAndLibraryScope() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let other = try ResearchTopicFixture.make(samples: 2); defer { other.cleanup() }
        let requestsDir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: requestsDir) }

        let before = try f.snapshot()
        // Timeout with no app running withdraws the request.
        let timedOut = try ResearchTopicSaveQueue.submitAndWait(
            draft: f.week1(),
            figuresFolder: nil,
            libraryRoot: f.root,
            requestsDirectory: requestsDir,
            timeout: 0.15,
            pollInterval: 0.02
        )
        #expect(timedOut.state == "noAnswer" && timedOut.writer == nil)

        // App polling afterwards must find nothing to carry out.
        let assets = LibraryAssetService(libraryStore: LibraryStore())
        #expect(ResearchTopicSaveQueue.processNext(requestsDirectory: requestsDir, lease: f.lease, assets: assets, filling: ResearchEvidenceStandIn()) == false)
        #expect(try f.snapshot() == before)

        // Stage a pending request manually for `f.root`, and verify `other.lease` (different Library) and a read-only lease ignore it.
        let pendingURL = requestsDir.appending(path: "pending-manual", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pendingURL, withIntermediateDirectories: true)
        let request = ResearchSaveRequest(
            requestID: "manual",
            libraryRoot: LibraryWriteLease.canonicalPath(of: f.root),
            createdAt: "2026-12-19T00:00:00Z",
            draft: f.week1(),
            hasFigures: false
        )
        try ResearchTopicStore.makeEncoder().encode(request).write(to: pendingURL.appending(path: "request.json"))

        #expect(ResearchTopicSaveQueue.processNext(requestsDirectory: requestsDir, lease: other.lease, assets: assets, filling: ResearchEvidenceStandIn()) == false)
        let readOnlyLease = LibraryWriteLease(lockDirectory: f.leaseDirectory)
        _ = readOnlyLease.acquire(rootURL: f.root)
        #expect(ResearchTopicSaveQueue.processNext(requestsDirectory: requestsDir, lease: readOnlyLease, assets: assets, filling: ResearchEvidenceStandIn()) == false)
        #expect(FileManager.default.fileExists(atPath: pendingURL.path))
    }

    @Test("A submission asks the open app first: without an answer nothing is calculated, and a name left in the lock file is no app")
    func askedBeforeTheWork() throws {
        let w = try ResearchTopicSubmitTests.World.make(); defer { w.cleanup() }
        let draft = try w.write(w.draft())
        let words = ["--draft", draft.path, "--sample", w.e.s.uidA]
        let app = LibraryWriteLease(lockDirectory: w.scratch.appending(path: "lease", directoryHint: .isDirectory))
        #expect(!app.appSeemsToHold(w.e.root))
        #expect(app.acquire(rootURL: w.e.root) == .writable && app.appSeemsToHold(w.e.root))

        // What another command handed over, or a crashed app left behind, is no answer.
        let requests = w.scratch.appending(path: "requests", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: requests.appending(path: "processing-other"), withIntermediateDirectories: true)
        let silent = try w.run(words)
        let result = try ResearchTopicSubmitTests.decode(silent)
        #expect(silent.exitCode == 3 && result.state == "notSaved" && result.save?.state == "noAnswer" && result.analysis == "notRun" && result.figures == nil)
        #expect(result.reason?.contains("⌘Q") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: requests.path) == ["processing-other"], "the question is taken back")

        // An app that answers: one of another version leaves the question alone, this one takes it and then the update.
        let assets = w.e.service
        let question = requests.appending(path: "asking-older.json")
        try JSONEncoder().encode(ResearchTopicSaveQueue.Question(schema: "spinlab.research-save-request/v0", libraryRoot: LibraryWriteLease.canonicalPath(of: w.e.root))).write(to: question)
        #expect(!ResearchTopicSaveQueue.processNext(requestsDirectory: requests, lease: app, assets: assets, filling: ThreeOmegaResearchEvidence.Filling()))
        #expect(FileManager.default.fileExists(atPath: question.path))
        try FileManager.default.removeItem(at: question)
        let open = PretendApp { running in
            while !running.isCancelled {
                _ = ResearchTopicSaveQueue.processNext(requestsDirectory: requests, lease: app, assets: assets, filling: ThreeOmegaResearchEvidence.Filling())
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        let saved = try ResearchTopicSubmitTests.decode(w.run(words))
        #expect(saved.save?.state == "saved" && saved.save?.writer == "app", "\(saved)")
        open.cancel()
        app.release()

        // The process died and its number belongs to another program now: nobody answers, and the lock is free.
        let locks = w.scratch.appending(path: "lease", directoryHint: .isDirectory)
        let file = locks.appending(path: try #require(try FileManager.default.contentsOfDirectory(atPath: locks.path).first { $0.hasSuffix(".lock") }))
        try Data("app \(getpid())\n".utf8).write(to: file)
        #expect(app.appSeemsToHold(w.e.root))
        let free = try ResearchTopicSubmitTests.decode(w.run(words))
        #expect(free.save?.state == "alreadyStored" && free.save?.writer == "command", "\(free)")
    }

    /// A save that stays unfinished until the test lets it go on.
    private final class HeldSave: @unchecked Sendable {
        private let lock = NSLock()
        private var begun = false, released = false
        var hasBegun: Bool { lock.lock(); defer { lock.unlock() }; return begun }
        private var isReleased: Bool { lock.lock(); defer { lock.unlock() }; return released }
        func release() { lock.lock(); released = true; lock.unlock() }
        func hold() {
            lock.lock(); begun = true; lock.unlock()
            while !isReleased { Thread.sleep(forTimeInterval: 0.01) }
        }
    }

    /// The command side blocks its thread, which must not be one that the app's loops need.
    private func onThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in Thread { done.resume(returning: work()) }.start() }
    }

    @Test("The app answers a question while it is still busy with a save", .timeLimit(.minutes(2)))
    func answeredWhileBusy() async throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let requests = try makeTempDir(); defer { try? FileManager.default.removeItem(at: requests) }
        let figures = try f.figureFolder(sampleUID: f.uids[0], datasetID: f.datasetIDs[0]); defer { try? FileManager.default.removeItem(at: figures) }
        let (root, lease, draft, held) = (f.root, f.lease, f.week1(), HeldSave())
        defer { held.release() }
        let app = Task.detached {
            await ResearchTopicSaveQueue.runLoop(
                filling: ResearchEvidenceStandIn(answer: { _ in held.hold(); return .notComputable }),
                requestsDirectory: requests, lease: lease, pollInterval: .milliseconds(10)
            )
        }
        defer { app.cancel() }
        async let saved = onThread { try? ResearchTopicSaveQueue.submitAndWait(draft: draft, figuresFolder: figures, libraryRoot: root, requestsDirectory: requests) }
        while !held.hasBegun { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await onThread { try? ResearchTopicSaveQueue.appTakesRequests(for: root, requestsDirectory: requests) } == true)
        held.release()
        #expect(await saved?.state == "saved")
    }

    @Test("Isolated and ordinary request folders never cross")
    func isolatedVsOrdinarySeparation() throws {
        let isoConfig = try makeTempDir(); defer { try? FileManager.default.removeItem(at: isoConfig) }
        let isoLibrary = try makeTempDir(); defer { try? FileManager.default.removeItem(at: isoLibrary) }
        let config = IsolatedLaunch.Configuration(configDirectory: isoConfig, libraryRoot: isoLibrary)

        let isoDir = ResearchTopicSaveQueue.defaultRequestsDirectory(isolation: config)
        let ordDir = ResearchTopicSaveQueue.defaultRequestsDirectory(isolation: nil)
        #expect(isoDir.standardizedFileURL.path == isoConfig.appending(path: ResearchTopicSaveQueue.folderName).standardizedFileURL.path)
        #expect(isoDir.standardizedFileURL.path != ordDir.standardizedFileURL.path)
    }

    @Test("App-side topic save does not trigger whole-Library automatic publish")
    @MainActor
    func doesNotTriggerWholeLibraryAutoPublish() throws {
        let f = try ResearchTopicFixture.make(samples: 10); defer { f.cleanup() }
        let requestsDir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: requestsDir) }

        var publishCount = 0
        let publisher = StubWebLibraryPublisher { publishCount += 1 }
        let publishStore = PublishFeatureStore(publisher: publisher)
        publishStore.autoPublishEnabled = true

        let pendingURL = requestsDir.appending(path: "pending-autopub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pendingURL, withIntermediateDirectories: true)
        let request = ResearchSaveRequest(
            requestID: "autopub",
            libraryRoot: LibraryWriteLease.canonicalPath(of: f.root),
            createdAt: "2026-12-19T00:00:00Z",
            draft: f.week1(),
            hasFigures: false
        )
        try ResearchTopicStore.makeEncoder().encode(request).write(to: pendingURL.appending(path: "request.json"))

        let assets = LibraryAssetService(libraryStore: LibraryStore())
        #expect(ResearchTopicSaveQueue.processNext(requestsDirectory: requestsDir, lease: f.lease, assets: assets, filling: ResearchEvidenceStandIn()) == true)
        #expect(publishCount == 0)
        #expect(publishStore.outcome == .idle)
    }
}

private final class StubWebLibraryPublisher: WebLibraryPublishingCapability, @unchecked Sendable {
    private let onPublish: () -> Void
    init(onPublish: @escaping () -> Void) { self.onPublish = onPublish }
    func publishWebLibrary(
        publishRootURL: URL,
        libraryRootURL: URL,
        webRepoURL: URL, approvedRemovals: String?,
        onOutput: @escaping @Sendable (_ kind: WebLibraryPublishOutputKind, _ line: String) -> Void
    ) async throws -> Int32 {
        onPublish()
        return 0
    }
}
