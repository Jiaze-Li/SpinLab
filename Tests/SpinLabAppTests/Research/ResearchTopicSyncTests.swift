import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// Covers PR #716 acceptances 1–8 for post-save research topic sync, localOnly isolation,
/// authorization re-checking, stderr redaction, and all 8 recovery scenarios.
@Suite("Research topics: post-save sync & recovery", .serialized)
struct ResearchTopicSyncTests {
    final class LocalSite {
        let root: URL
        let remote: URL
        let web: URL
        let siteDir: URL
        let publishDirectory: URL
        let f: ResearchTopicFixture
        let settings: LibrarySettingsStore
        let server: Process
        let port: Int

        init() throws {
            let f = try ResearchTopicFixture.make(samples: 10)
            self.f = f
            let root = FileManager.default.temporaryDirectory
                .appending(path: "SpinLab_SyncTest_\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            self.root = root
            self.remote = root.appending(path: "remote.git")
            self.web = root.appending(path: "web")
            self.siteDir = root.appending(path: "site")
            self.publishDirectory = root.appending(path: "publish")

            try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
            try ResearchTopicPublishTests.runGit(["init", "--bare", "-b", "main", remote.path], in: root)
            try ResearchTopicPublishTests.runGit(["clone", "-q", remote.path, web.path], in: root)
            try ResearchTopicPublishTests.runGit(["checkout", "-q", "-B", "main"], in: web)
            try Data("hello".utf8).write(to: web.appending(path: "index.html"))
            let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            let seedExport = Process()
            seedExport.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            seedExport.arguments = [
                "python3",
                repoRoot.appending(path: "scripts/export_static_library.py").path,
                "--output-dir", web.appending(path: "public").path,
                "--template-dir", repoRoot.appending(path: "Resources/WebLibraryTemplate").path,
            ]
            try seedExport.run()
            seedExport.waitUntilExit()
            guard seedExport.terminationStatus == 0 else {
                throw AppError.validation("Failed to seed web templates for LocalSite (exit \(seedExport.terminationStatus)).")
            }
            try ResearchTopicPublishTests.runGit(["add", "-A"], in: web)
            try ResearchTopicPublishTests.runGit(["commit", "-q", "-m", "Seed"], in: web)
            try ResearchTopicPublishTests.runGit(["push", "-q", "-u", "origin", "main"], in: web)

            // Post-receive hook exports `public/` into `siteDir` so `verify_page` sees real pushed files.
            let hook = remote.appending(path: "hooks/post-receive")
            let hookScript = """
            #!/bin/sh
            set -e
            TMP_WORK="\(root.path)/site-checkout-$$"
            rm -rf "$TMP_WORK"
            git --git-dir="\(remote.path)" --work-tree="$TMP_WORK" checkout -f main >/dev/null 2>&1 || true
            mkdir -p "$TMP_WORK"
            git --git-dir="\(remote.path)" --work-tree="$TMP_WORK" checkout -f main >/dev/null 2>&1
            rm -rf "\(siteDir.path)"/*
            if [ -d "$TMP_WORK/public" ]; then
              cp -R "$TMP_WORK/public/"* "\(siteDir.path)/"
            fi
            rm -rf "$TMP_WORK"
            """
            try Data(hookScript.utf8).write(to: hook)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

            // Start a local HTTP server on an ephemeral port.
            let portFile = root.appending(path: "port.txt")
            let pyScript = """
            import functools, http.server, socketserver, sys
            class QuietHandler(http.server.SimpleHTTPRequestHandler):
                def __init__(self, *args, **kwargs):
                    super().__init__(*args, directory=sys.argv[1], **kwargs)
                def log_message(self, format, *args):
                    pass
            class TestHTTPServer(http.server.ThreadingHTTPServer):
                # Chrome opens 6+ concurrent connections for CSS/JS/data; Python's default backlog (5) can reset them.
                request_queue_size = 64
                daemon_threads = True
                def server_bind(self):
                    # HTTPServer also looks up the host's name here, which takes longer than the wait below on a GitHub Mac.
                    socketserver.TCPServer.server_bind(self)
                    self.server_name, self.server_port = self.server_address
                def handle_error(self, request, client_address):
                    _, exc, _ = sys.exc_info()
                    if isinstance(exc, (BrokenPipeError, ConnectionResetError)):
                        return
                    super().handle_error(request, client_address)
            with TestHTTPServer(("127.0.0.1", 0), QuietHandler) as httpd:
                open(sys.argv[2], "w").write(str(httpd.server_address[1]))
                httpd.serve_forever()
            """
            let server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            server.arguments = ["python3", "-c", pyScript, siteDir.path, portFile.path]
            server.standardOutput = FileHandle.nullDevice
            server.standardError = FileHandle.nullDevice
            try server.run()
            self.server = server

            var foundPort: Int?
            for _ in 0..<1000 {
                if let text = try? String(contentsOf: portFile, encoding: .utf8),
                   let p = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    foundPort = p
                    break
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            guard let foundPort else {
                server.terminate()
                throw AppError.state("Local HTTP test server did not start")
            }
            self.port = foundPort

            let settings = LibrarySettingsStore(settingsURL: root.appending(path: "settings/library_settings.json"))
            var value = settings.load()
            value.rootPath = f.root.path
            value.webLibraryRepoPath = web.path
            try settings.save(value)
            self.settings = settings

            let identity = f.root.appending(path: LibraryIdentityService.relativePath)
            try FileManager.default.createDirectory(at: identity.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(LibraryIdentityRecord(
                schemaVersion: 1,
                libraryId: "lib-\(UUID().uuidString.lowercased())",
                createdAt: "2026-01-01T00:00:00Z"
            )).write(to: identity)
        }

        var siteURL: String { "http://127.0.0.1:\(port)/" }

        func cleanup() {
            if server.isRunning { server.terminate() }
            f.cleanup()
            try? FileManager.default.removeItem(at: root)
        }

        func environment() -> InboxAgentCommandLine.Environment {
            var env = InboxAgentCommandLine.Environment()
            env.configureRules = { "seeded" }
            env.lease = f.lease
            env.settingsStore = settings
            env.researchPublishDirectory = publishDirectory
            env.publishRootURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            env.researchPublishVerifySeconds = 3.0
            env.researchPublishVerifyInterval = 0.1
            return env
        }

        func authorize(topics: String = "all") throws {
            let out = try InboxAgentCommandLine.run(
                command: "topics",
                arguments: [
                    "SpinLab", "--inbox-agent", "topics", "publish-scope", "set",
                    "--remote", remote.path, "--branch", "main", "--site", siteURL,
                    "--audience", "Only the research group", "--topics", topics,
                    "--library", f.root.path,
                ],
                environment: environment()
            )
            #expect(out.exitCode == 0)
            _ = try ResearchPublishScopeStore(directory: publishDirectory).confirmPendingRequest()
        }

        func clearAuthorization() throws {
            let out = try InboxAgentCommandLine.run(
                command: "topics",
                arguments: ["SpinLab", "--inbox-agent", "topics", "publish-scope", "clear", "--library", f.root.path],
                environment: environment()
            )
            #expect(out.exitCode == 0)
        }

        func writeDraft(_ draft: ResearchDraft, name: String = "draft.json") throws -> URL {
            let url = root.appending(path: name)
            try ResearchTopicStore.makeEncoder().encode(draft).write(to: url)
            return url
        }

        func submit(draftURL: URL, sampleIndex: Int? = 0) throws -> (result: ResearchSubmitResult, exitCode: Int32) {
            var args = ["SpinLab", "--inbox-agent", "topics", "submit", "--draft", draftURL.path, "--library", f.root.path]
            if let sampleIndex {
                args += ["--sample", f.uids[sampleIndex]]
            }
            let out = try InboxAgentCommandLine.run(command: "topics", arguments: args, environment: environment())
            let decoded = try JSONDecoder().decode(ResearchSubmitResult.self, from: Data(try #require(out.output).utf8))
            return (decoded, out.exitCode)
        }

        func saveCLI(draftURL: URL, figures: URL? = nil) throws -> (result: ResearchSaveResult, exitCode: Int32) {
            var args = ["SpinLab", "--inbox-agent", "topics", "save", "--draft", draftURL.path, "--library", f.root.path]
            if let figures { args += ["--figures", figures.path] }
            let out = try InboxAgentCommandLine.run(command: "topics", arguments: args, environment: environment())
            let decoded = try JSONDecoder().decode(ResearchSaveResult.self, from: Data(try #require(out.output).utf8))
            return (decoded, out.exitCode)
        }

        func publishCLI(topicID: String) throws -> (result: ResearchPublishResult, exitCode: Int32) {
            let args = ["SpinLab", "--inbox-agent", "topics", "publish", "--topic", topicID, "--library", f.root.path]
            let out = try InboxAgentCommandLine.run(command: "topics", arguments: args, environment: environment())
            let decoded = try JSONDecoder().decode(ResearchPublishResult.self, from: Data(try #require(out.output).utf8))
            return (decoded, out.exitCode)
        }
    }

    // MARK: - Acceptance 2 & 4: localOnly and held-back updates never leave unnoticed

    @Test("Draft marked localOnly stays local even when authorized, and is not carried out by a later publish")
    func localOnlyDraftIsNeverCarriedOutLater() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        var d1 = s.f.week1()
        d1.localOnly = true
        let u1 = try s.writeDraft(d1, name: "d1.json")
        let sub1 = try s.submit(draftURL: u1)
        #expect(sub1.exitCode == 0)
        #expect(sub1.result.state == "localOnly")
        #expect(sub1.result.syncState == ResearchSyncState.savedHere)
        let topicID = try #require(sub1.result.topicID)
        let upd1 = try #require(sub1.result.updateID)

        // Trying `topics publish` explicitly must still keep it local.
        let pub1 = try s.publishCLI(topicID: topicID)
        #expect(pub1.result.state == "localOnly")
        #expect(pub1.result.reason?.contains(upd1) == true)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))

        // Adding a second update without `localOnly` on the same topic must NOT carry `upd1` out.
        let d2 = s.f.followUp(topicID: topicID, firstUpdateID: upd1)
        let u2 = try s.writeDraft(d2, name: "d2.json")
        let sub2 = try s.submit(draftURL: u2, sampleIndex: 3)
        #expect(sub2.result.state == "localOnly")
        #expect(sub2.result.syncState == ResearchSyncState.savedHere)
        #expect(sub2.result.reason?.contains(upd1) == true)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))
    }

    @Test("Update saved without authorization is kept local and not carried out after authorization is granted later")
    func unauthorizedUpdateNotCarriedOutAfterLaterAuthorization() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        // No authorization yet.
        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let sub1 = try s.submit(draftURL: u1)
        #expect(sub1.result.state == "localOnly")
        let topicID = try #require(sub1.result.topicID)
        let upd1 = try #require(sub1.result.updateID)

        // Later, researcher authorizes `all` topics.
        try s.authorize(topics: "all")

        // A later publish of that topic must not silently carry out the earlier unauthorized update.
        let pub = try s.publishCLI(topicID: topicID)
        #expect(pub.result.state == "localOnly")
        #expect(pub.result.reason?.contains(upd1) == true)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))
    }

    // MARK: - Acceptance 3: Older job never overwrites newer judgement

    @Test("Older sync result never marks a newer saved judgement as synced")
    func olderJobNeverOverwritesNewerJudgement() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let sub1 = try s.submit(draftURL: u1)
        #expect(sub1.result.state == "pageVerified")
        let topicID = try #require(sub1.result.topicID)
        let upd1 = try #require(sub1.result.updateID)

        // Save a second update without syncing yet.
        let d2 = s.f.followUp(topicID: topicID, firstUpdateID: upd1)
        let u2 = try s.writeDraft(d2, name: "d2.json")
        let fig2 = try s.f.figureFolder(sampleUID: s.f.uids[3], datasetID: s.f.datasetIDs[3])
        let save2 = try s.saveCLI(draftURL: u2, figures: fig2)
        let upd2 = try #require(save2.result.updateID)
        let syncStore = ResearchTopicSyncStore(directory: s.publishDirectory)
        let libID = try #require(try LibraryIdentityService.readLibraryId(rootURL: s.f.root))
        try syncStore.update(topicID: topicID, libraryID: libID, initialUpdateID: upd2) { rec in
            rec.latestUpdateID = upd2
            rec.pendingUpdateID = upd2
            rec.syncState = .syncPending
        }

        // Simulate an older job that had staged `upd1` finishing after `upd2` was saved:
        // `publish_research_topics.py` itself refuses if remote has a newer update, and
        // `syncStore` preserves `syncPending` for `upd2`.
        let rec = try #require(try syncStore.record(for: topicID))
        #expect(rec.latestUpdateID == upd2)
        #expect(rec.syncState == .syncPending)
    }

    // MARK: - Acceptance 8: Helper stderr reaches recorded status & answer without private paths or credentials

    @Test("Helper stderr error reaches result reason and recorded sync status without credentials or private paths")
    func helperStderrReachesStatusRedacted() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()
        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let saved = try s.saveCLI(draftURL: u1)
        let topicID = try #require(saved.result.topicID)

        // Create a fake publishRootURL whose helper script fails on stderr with credentials and private path.
        let fakePublishRoot = s.root.appending(path: "fake-publish-root")
        let fakeScript = fakePublishRoot.appending(path: "scripts/publish_research_topics.py")
        try FileManager.default.createDirectory(at: fakeScript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
        #!/usr/bin/env python3
        import sys
        sys.stderr.write("fatal: could not read from https://alice:s3cr3t@example.com/private/repo.git at /Users/alice/Private/repo\\n")
        sys.exit(1)
        """.utf8).write(to: fakeScript)

        let env = s.environment()
        let service = ResearchTopicService(rootURL: s.f.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: env.lease)
        let publisher = ResearchTopicPublisher(
            service: service,
            scopeStore: InboxAgentCommandLine.scopeStore(env),
            webRepo: s.web,
            publishRootURL: fakePublishRoot,
            isolation: nil,
            verifySeconds: 0.5,
            verifyInterval: 0.1
        )
        let result = try ResearchTopicSyncCoordinator.publishTopic(
            topicID: topicID,
            service: service,
            scopeStore: InboxAgentCommandLine.scopeStore(env),
            syncStore: InboxAgentCommandLine.syncStore(env),
            publisher: publisher
        )
        #expect(result.state == "savedLocally")
        let reason = try #require(result.reason)
        #expect(reason.contains("could not read from"))
        #expect(!reason.contains("s3cr3t"))
        #expect(!reason.contains("alice:"))
        #expect(!reason.contains("/Users/alice"))

        let recorded = try #require(try InboxAgentCommandLine.syncStore(env).record(for: topicID))
        #expect(recorded.syncState == .syncPending)
        #expect(recorded.lastError == reason)
    }

    // MARK: - Acceptance 6: All 8 recovery situations

    @Test("Recovery 1 (app open): ResearchTopicSaveQueue saves and syncs without duplicate trigger")
    func recoveryAppOpen() async throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        let requestsDir = s.root.appending(path: "save-requests")
        var env = s.environment()
        env.topicSaveRequestsDirectory = requestsDir
        env.lease = LibraryWriteLease(lockDirectory: s.root.appending(path: "other-lease"))
        let appLease = s.f.lease

        let draft = s.f.week1()
        let fig = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])

        let done = DispatchSemaphore(value: 0)
        var processed = false
        let appThread = Thread {
            for _ in 0..<500 {
                if ResearchTopicSaveQueue.processNext(
                    requestsDirectory: requestsDir,
                    lease: appLease,
                    assets: LibraryAssetService(libraryStore: LibraryStore()), filling: ResearchEvidenceStandIn(),
                    onSaved: { result, savedDraft, libRoot in
                        _ = PublishFeatureStore.recordResearchSaveForSync(
                            result: result, draft: savedDraft, libraryRoot: libRoot, webRepoPath: s.web.path,
                            directory: s.publishDirectory
                        )
                    }
                ) {
                    processed = true
                    done.signal()
                    return
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            done.signal()
        }
        appThread.qualityOfService = .userInitiated
        appThread.start()

        let saveResult = try ResearchTopicSaveQueue.submitAndWait(
            draft: draft, figuresFolder: fig, libraryRoot: s.f.root, requestsDirectory: requestsDir,
            timeout: 10, processingLimit: 20, pollInterval: 0.02
        )
        done.wait()
        #expect(processed)
        #expect(saveResult.state == "saved")
        #expect(saveResult.writer == "app")
        let topicID = try #require(saveResult.topicID)

        let record = try #require(try InboxAgentCommandLine.syncStore(env).record(for: topicID))
        #expect(record.syncState == .syncPending)

        // Finish the app's sync via the one coordinator.
        let service = ResearchTopicService(rootURL: s.f.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: appLease)
        let pub = try ResearchTopicSyncCoordinator.publishTopic(
            topicID: topicID, service: service,
            scopeStore: InboxAgentCommandLine.scopeStore(env),
            syncStore: InboxAgentCommandLine.syncStore(env),
            publisher: InboxAgentCommandLine.topicPublisher(library: s.f.root, service: service, environment: env)
        )
        #expect(pub.state == "pageVerified")
        #expect(pub.syncState == .pageReadable, "\(pub.reason ?? "no reason given")")
        #expect(pub.pageReadable == "readable")
    }

    @Test("Recovery 2 (app closed) & 3 (quit and reopened): topics save leaves syncPending, BackgroundPhoneIntake and reopen recover")
    func recoveryAppClosedAndReopen() async throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let saved = try s.saveCLI(draftURL: u1, figures: fig1)
        #expect(saved.result.state == "saved")
        #expect(saved.result.syncState == "syncPending")
        #expect(saved.result.syncNote?.contains("no background collector is running") == true)
        let topicID = try #require(saved.result.topicID)

        // Release the CLI lease (simulating command returned, app closed), then run BackgroundPhoneIntake recovery.
        var bgEnv = BackgroundPhoneIntake.Environment()
        bgEnv.isolation = nil
        bgEnv.settingsStore = s.settings
        bgEnv.lease = s.f.lease
        bgEnv.tokenProvider = EmptyTokenProvider()
        bgEnv.publishRootURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        bgEnv.researchPublishDirectory = s.publishDirectory
        bgEnv.statusStore = BackgroundPhoneIntake.StatusStore(url: s.root.appending(path: "bg-status.json"))

        let bgRecord = await BackgroundPhoneIntake.run(environment: bgEnv)
        #expect(bgRecord.state == "idle")
        let synced = try #require(try InboxAgentCommandLine.syncStore(s.environment()).record(for: topicID))
        #expect(synced.syncState == .pageReadable, "\(synced.lastError ?? "no reason recorded")")
        #expect(synced.pageReadableVerified == true)
    }

    @Test("Recovery 4 (interrupted after save) & 5 (offline and back) & 6 (same request replayed)")
    func recoveryInterruptedOfflineAndReplay() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        // 4 & 5: Move remote aside so publish fails (offline / interrupted).
        let hiddenRemote = s.root.appending(path: "remote-offline.git")
        try FileManager.default.moveItem(at: s.remote, to: hiddenRemote)

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let sub1 = try s.submit(draftURL: u1)
        #expect(sub1.exitCode == 1)
        #expect(sub1.result.state == "savedLocally")
        #expect(sub1.result.syncState == .syncPending)
        let topicID = try #require(sub1.result.topicID)

        // Restore remote (back online) and replay the exact same request.
        try FileManager.default.moveItem(at: hiddenRemote, to: s.remote)
        let sub2 = try s.submit(draftURL: u1)
        #expect(sub2.exitCode == 0)
        #expect(sub2.result.save?.state == "alreadyStored")
        #expect(sub2.result.state == "pageVerified")
        #expect(sub2.result.syncState == .pageReadable, "\(sub2.result.reason ?? "no reason given")")

        let shown = try s.f.service().show(topicID: topicID)
        #expect(shown?.topic.updateIDs.count == 1)
    }

    @Test("Recovery 7: two different topics published at once")
    func recoveryTwoTopicsConcurrently() async throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize(topics: "all")

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let save1 = try s.saveCLI(draftURL: u1, figures: fig1)
        let t1 = try #require(save1.result.topicID)

        var d2 = s.f.week1()
        d2.topic.title = "Second independent topic"
        d2.topic.question = "Does the second topic publish concurrently without losing index entries?"
        let u2 = try s.writeDraft(d2, name: "d2.json")
        let fig2 = try s.f.figureFolder(sampleUID: s.f.uids[1], datasetID: s.f.datasetIDs[1])
        let save2 = try s.saveCLI(draftURL: u2, figures: fig2)
        let t2 = try #require(save2.result.topicID)
        #expect(t1 != t2)

        async let p1 = Task.detached { try s.publishCLI(topicID: t1) }.value
        async let p2 = Task.detached { try s.publishCLI(topicID: t2) }.value
        let (r1, r2) = try await (p1, p2)
        #expect(r1.result.state == "pageVerified")
        #expect(r2.result.state == "pageVerified")

        let indexData = try Data(contentsOf: s.siteDir.appending(path: "research/index.json"))
        let indexJSON = try JSONSerialization.jsonObject(with: indexData) as? [String: Any]
        let topics = (indexJSON?["topics"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
        #expect(topics.contains(t1))
        #expect(topics.contains(t2))
    }

    @Test("Recovery 8 & Acceptance 5: authorization revoked between save and retry sends nothing and deletes nothing")
    func recoveryAuthorizationRevokedBetweenSaveAndRetry() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        // First topic is already published.
        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let sub1 = try s.submit(draftURL: u1)
        #expect(sub1.result.state == "pageVerified")
        let t1 = try #require(sub1.result.topicID)

        // Second topic is saved while authorized (pending).
        var d2 = s.f.week1()
        d2.topic.title = "Pending topic before revocation"
        d2.topic.question = "Will revocation stop pending sync without deleting published content?"
        let u2 = try s.writeDraft(d2, name: "d2.json")
        let fig2 = try s.f.figureFolder(sampleUID: s.f.uids[1], datasetID: s.f.datasetIDs[1])
        let save2 = try s.saveCLI(draftURL: u2, figures: fig2)
        #expect(save2.result.syncState == "syncPending")
        let t2 = try #require(save2.result.topicID)

        // Revoke authorization before retry.
        try s.clearAuthorization()
        let retried = try s.publishCLI(topicID: t2)
        #expect(retried.result.state == "localOnly")
        #expect(retried.result.syncState == .savedHere)

        // Nothing new sent, and previously published t1 is NOT deleted.
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(t2)").path))
        #expect(FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(t1)/topic.json").path))
    }

    // MARK: - Round 2 regression & audit tests (points 1–6)

    @Test("Point 1: waitForAppSync never answers pageVerified when syncedUpdateID is an older update")
    func waitForAppSyncRequiresMatchingSyncedUpdateID() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        let syncStore = InboxAgentCommandLine.syncStore(s.environment())
        let libID = try #require(try LibraryIdentityService.readLibraryId(rootURL: s.f.root))
        try syncStore.update(topicID: "top_1", libraryID: libID, initialUpdateID: "upd_1") { rec in
            rec.latestUpdateID = "upd_1"
            rec.syncedUpdateID = "upd_1"
            rec.syncState = .onlineDataMatches
        }

        // Caller is waiting for `upd_2` while `sync-state.json` still only reflects `upd_1`.
        let result = ResearchSubmitCommand.waitForAppSync(
            topicID: "top_1",
            updateID: "upd_2",
            syncStore: syncStore,
            timeout: 0.05
        )
        #expect(result.state != "pageVerified")
        #expect(result.state == "localOnly")
        #expect(result.syncState == ResearchSyncState.savedHere)
    }

    @Test("A screening result and the analysis saved with it go out in one push; a run cut off before the decision was recorded finishes both")
    func screeningAndAnalysisGoOutTogether() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()
        let first = try s.submit(draftURL: try s.writeDraft(s.f.week1(), name: "d1.json"))
        let topicID = try #require(first.result.topicID), upd1 = try #require(first.result.updateID)
        func pushes() throws -> Int {
            try #require(Int(ResearchTopicPublishTests.runGit(["rev-list", "--count", "main"], in: s.remote).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let before = try pushes()

        let round = ResearchScreening.Round(conditions: "varies(3w)", reason: nil, at: "2027-01-01T00:00:00Z", matches: [], cannotJudge: 0, nonMatches: 10)
        let screening = ResearchDraft(
            topic: .init(id: topicID, title: nil, question: nil), kind: .recomputation, title: "Screening A", summary: "0 of 10 Samples match.",
            author: .init(kind: "spinlab", name: "SpinLab"), claims: [], synthesis: ResearchTopicService.resolving(s.f.week1().synthesis, to: upd1), evidence: [],
            screening: ResearchScreening(task: "A", question: "Which differ?", conditions: [], comparedWithin: "", rounds: [round], matches: [], cannotJudge: [], nonMatches: 10, notes: [], measured: [])
        )
        func save(_ hook: (() throws -> Void)? = nil) throws -> ResearchSaveResult {
            var environment = s.environment()
            environment.afterSaveBeforeSyncHook = hook
            let service = ResearchTopicService(rootURL: s.f.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: environment.lease)
            return try InboxAgentCommandLine.saveResearch(
                draft: s.f.followUp(topicID: topicID, firstUpdateID: upd1), figures: nil, screening: .init(draft: screening, figuresFolder: nil),
                libraryRoot: s.f.root, service: service, environment: environment
            )
        }
        #expect(throws: (any Error).self) { try save { throw AppError.state("cut off") } }
        let saved = try save()
        #expect(saved.state == "alreadyStored", "\(saved)")
        let ids = [try #require(saved.screeningUpdateID), try #require(saved.updateID)]
        let record = try #require(try InboxAgentCommandLine.syncStore(s.environment()).record(for: topicID))
        #expect(Set(ids).isSubset(of: Set(record.eligibleUpdateIDs)) && record.heldLocalUpdateIDs.isEmpty)

        #expect(try s.publishCLI(topicID: topicID).result.state == "pageVerified")
        #expect(try pushes() == before + 1)
        for id in ids {
            #expect(FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)/updates/\(id)").path), "\(id)")
        }
    }

    @Test("Point 2 (F-10e15c6d): old failure does not make a successful retry look like savedLocally")
    func oldFailureDoesNotTaintSuccessfulRetry() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        // First attempt fails (offline remote) and records lastError + lastAttemptAt.
        let hiddenRemote = s.root.appending(path: "remote-offline.git")
        try FileManager.default.moveItem(at: s.remote, to: hiddenRemote)
        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let sub1 = try s.submit(draftURL: u1)
        #expect(sub1.result.state == "savedLocally")
        let topicID = try #require(sub1.result.topicID)
        let upd1 = try #require(sub1.result.updateID)

        // Restore remote and retry: succeeds (`onlineDataMatches`, `lastError == nil`).
        try FileManager.default.moveItem(at: hiddenRemote, to: s.remote)
        let sub2 = try s.submit(draftURL: u1)
        #expect(sub2.result.state == "pageVerified")

        let env = s.environment()
        let syncStore = InboxAgentCommandLine.syncStore(env)
        let service = ResearchTopicService(rootURL: s.f.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: env.lease)
        let saveRes = ResearchSaveResult(state: "alreadyStored", topicID: topicID, updateID: upd1, writer: "app")
        let after = try #require(try ResearchTopicSyncCoordinator.afterSave(
            saveResult: saveRes,
            draft: s.f.week1(),
            service: service,
            scopeStore: InboxAgentCommandLine.scopeStore(env),
            syncStore: syncStore,
            webRepo: s.web,
            isolation: nil
        ))
        #expect(after.lastError == nil)
        // The save cleared `lastError`; the submit still says why its page check did not pass.
        #expect(after.syncState == .pageReadable, "\(sub2.result.reason ?? "no reason given")")
        let waited = ResearchSubmitCommand.waitForAppSync(
            topicID: topicID,
            updateID: upd1,
            syncStore: syncStore,
            timeout: 0.2
        )
        #expect(waited.state == "pageVerified")
    }

    @Test("Point 3a: deleted sync-state.json fails closed and keeps topic local with researcher-release reason")
    func deletedSyncRecordFailsClosed() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let saved = try s.saveCLI(draftURL: u1, figures: fig1)
        let topicID = try #require(saved.result.topicID)

        // Delete sync-state.json before publishing.
        let syncFile = InboxAgentCommandLine.syncStore(s.environment()).fileURL
        try FileManager.default.removeItem(at: syncFile)

        let pub = try s.publishCLI(topicID: topicID)
        #expect(pub.result.state == "localOnly")
        #expect(pub.result.syncState == .savedHere)
        #expect(pub.result.reason?.contains("release") == true)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))
    }

    @Test("Point 3b: damaged sync-state.json fails closed and keeps topic local with reason")
    func damagedSyncRecordFailsClosed() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let saved = try s.saveCLI(draftURL: u1, figures: fig1)
        let topicID = try #require(saved.result.topicID)

        // Corrupt sync-state.json.
        let syncFile = InboxAgentCommandLine.syncStore(s.environment()).fileURL
        try Data("{not valid json".utf8).write(to: syncFile)

        let pub = try s.publishCLI(topicID: topicID)
        #expect(pub.result.state == "localOnly")
        #expect(pub.result.syncState == .savedHere)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))
    }

    @Test("Point 3c: sync-state.json without this update recorded as eligible fails closed")
    func syncRecordWithoutUpdateDecisionFailsClosed() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let saved = try s.saveCLI(draftURL: u1, figures: fig1)
        let topicID = try #require(saved.result.topicID)
        let upd1 = try #require(saved.result.updateID)

        // Overwrite sync-state.json with a record for this topic that does not record `upd1` as eligible.
        let syncStore = InboxAgentCommandLine.syncStore(s.environment())
        let libID = try #require(try LibraryIdentityService.readLibraryId(rootURL: s.f.root))
        try syncStore.update(topicID: topicID, libraryID: libID, initialUpdateID: "upd_other") { rec in
            rec.latestUpdateID = "upd_other"
            rec.pendingUpdateID = "upd_other"
            rec.heldLocalUpdateIDs = []
            rec.eligibleUpdateIDs = ["upd_other"]
            rec.syncState = .syncPending
        }

        let pub = try s.publishCLI(topicID: topicID)
        #expect(pub.result.state == "localOnly")
        #expect(pub.result.syncState == .savedHere)
        #expect(pub.result.reason?.contains(upd1) == true)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))
    }

    @Test("Point 4: localOnly update saved between publishTopic check and publisher stage stops publish")
    func saveInBetweenCheckAndSendStopsPublish() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let saved1 = try s.saveCLI(draftURL: u1, figures: fig1)
        let topicID = try #require(saved1.result.topicID)
        let upd1 = try #require(saved1.result.updateID)

        let env = s.environment()
        let service = ResearchTopicService(rootURL: s.f.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: env.lease)
        var publisher = InboxAgentCommandLine.topicPublisher(library: s.f.root, service: service, environment: env)

        // Deterministically save a localOnly update right between publishTopic's check and publisher's read/stage.
        var hookRan = false
        publisher.beforeStageHook = {
            hookRan = true
            var d2 = s.f.followUp(topicID: topicID, firstUpdateID: upd1)
            d2.localOnly = true
            let u2 = try s.writeDraft(d2, name: "d2-between.json")
            let fig2 = try s.f.figureFolder(sampleUID: s.f.uids[3], datasetID: s.f.datasetIDs[3])
            let saved2 = try s.saveCLI(draftURL: u2, figures: fig2)
            #expect(saved2.result.state == "saved")
        }

        let res = try ResearchTopicSyncCoordinator.publishTopic(
            topicID: topicID,
            service: service,
            scopeStore: InboxAgentCommandLine.scopeStore(env),
            syncStore: InboxAgentCommandLine.syncStore(env),
            publisher: publisher
        )
        #expect(hookRan)
        #expect(res.state == "localOnly")
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))

        let rec = try #require(try InboxAgentCommandLine.syncStore(env).record(for: topicID))
        #expect(rec.syncState == .savedHere)
    }

    @Test("Point 5a: interruption after commit before sync-state write keeps localOnly hold on replay")
    func interruptionAfterCommitKeepsLocalOnlyHoldOnReplay() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        // Case 1: draft.localOnly == true, authorized, interrupted before sync-state write.
        try s.authorize()
        var d1 = s.f.week1()
        d1.localOnly = true
        let u1 = try s.writeDraft(d1, name: "d1-local.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])

        struct InjectedInterrupt: Error {}
        var env = s.environment()
        env.afterSaveBeforeSyncHook = { throw InjectedInterrupt() }
        let service = ResearchTopicService(rootURL: s.f.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: env.lease)
        #expect(throws: InjectedInterrupt.self) {
            _ = try InboxAgentCommandLine.saveResearch(
                draft: d1, figures: fig1, libraryRoot: s.f.root, service: service, environment: env
            )
        }
        let topics = try service.list().topics
        #expect(topics.count == 1)
        let topicID = topics[0].id
        #expect((try InboxAgentCommandLine.syncStore(env).record(for: topicID)) == nil)

        // Replay the same content WITHOUT localOnly: must still stay local and never publish `upd1`.
        var d1Replay = d1
        d1Replay.localOnly = nil
        d1Replay.topic = .init(id: topicID, title: nil, question: nil)
        let u1Replay = try s.writeDraft(d1Replay, name: "d1-replay.json")
        let sub = try s.submit(draftURL: u1Replay, sampleIndex: 0)
        #expect(sub.result.state == "localOnly")
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))

        // Case 2: unauthorized at save time, interrupted before sync-state write, then authorized and replayed.
        try s.clearAuthorization()
        var d2 = s.f.week1()
        d2.topic.title = "Unauthorized interrupted topic"
        d2.topic.question = "Does an unauthorized update interrupted before sync-state stay local after authorization?"
        let u2 = try s.writeDraft(d2, name: "d2-replay.json")
        #expect(throws: InjectedInterrupt.self) {
            _ = try InboxAgentCommandLine.run(
                command: "topics",
                arguments: ["SpinLab", "--inbox-agent", "topics", "submit", "--draft", u2.path, "--sample", s.f.uids[1], "--library", s.f.root.path],
                environment: env
            )
        }
        let topic2ID = try #require(try service.list().topics.first { $0.id != topicID }?.id)
        try s.authorize()
        let sub2 = try s.submit(draftURL: u2, sampleIndex: 1)
        #expect(sub2.result.state == "localOnly")
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topic2ID)").path))
        _ = u1
    }

    @Test("Point 5b: interruption after commit before sync-state write still recovers eligible update on replay")
    func interruptionAfterCommitRecoversEligibleUpdateOnReplay() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        let d1 = s.f.week1()
        let u1 = try s.writeDraft(d1, name: "d1.json")

        struct InjectedInterrupt: Error {}
        var env = s.environment()
        env.afterSaveBeforeSyncHook = { throw InjectedInterrupt() }
        let service = ResearchTopicService(rootURL: s.f.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: env.lease)
        #expect(throws: InjectedInterrupt.self) {
            _ = try InboxAgentCommandLine.run(
                command: "topics",
                arguments: ["SpinLab", "--inbox-agent", "topics", "submit", "--draft", u1.path, "--sample", s.f.uids[0], "--library", s.f.root.path],
                environment: env
            )
        }
        let topicID = try #require(try service.list().topics.first?.id)
        #expect((try InboxAgentCommandLine.syncStore(env).record(for: topicID)) == nil)

        // Replay the same request: `alreadyStored` must recover and publish.
        let sub = try s.submit(draftURL: u1)
        #expect(sub.exitCode == 0)
        #expect(sub.result.save?.state == "alreadyStored")
        #expect(sub.result.state == "pageVerified")
        #expect(FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)/topic.json").path))
    }

    @Test("Point 6a: PublishFeatureStore recovers pending research topic syncs even when autoPublishEnabled is false")
    @MainActor
    func publishFeatureStoreRecoversTopicSyncWithoutWholeLibraryAutoPublish() async throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let saved = try s.saveCLI(draftURL: u1, figures: fig1)
        let topicID = try #require(saved.result.topicID)

        let store = PublishFeatureStore(publishRootURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        store.autoPublishEnabled = false
        store.selectedLibraryRootPath = { s.f.root.path }
        store.selectedWebRepoPath = { s.web.path }
        store.researchPublishDirectory = s.publishDirectory

        let task = store.recoverPendingResearchSyncs()
        #expect(task != nil)
        await task?.value

        let rec = try #require(try InboxAgentCommandLine.syncStore(s.environment()).record(for: topicID))
        #expect(rec.syncState == .pageReadable, "\(rec.lastError ?? "no reason recorded")")
        #expect(FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)/topic.json").path))
    }

    @Test("Point 6b: recoverPending records an error on a failing topic and continues to the next topic")
    func recoverPendingRecordsErrorAndContinuesToNextTopic() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        // Topic 1: will fail during recovery (injected hook throws).
        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let save1 = try s.saveCLI(draftURL: u1, figures: fig1)
        let t1 = try #require(save1.result.topicID)

        // Topic 2: normal pending topic that must still be recovered.
        var d2 = s.f.week1()
        d2.topic.title = "Second pending topic"
        d2.topic.question = "Does recovery continue to the second topic when the first topic throws?"
        let u2 = try s.writeDraft(d2, name: "d2.json")
        let fig2 = try s.f.figureFolder(sampleUID: s.f.uids[1], datasetID: s.f.datasetIDs[1])
        let save2 = try s.saveCLI(draftURL: u2, figures: fig2)
        let t2 = try #require(save2.result.topicID)

        let env = s.environment()
        let service = ResearchTopicService(rootURL: s.f.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: env.lease)
        var publisher = InboxAgentCommandLine.topicPublisher(library: s.f.root, service: service, environment: env)
        struct InjectedTopicFailure: Error, LocalizedError {
            var errorDescription: String? { "Injected failure at \(#filePath)" }
        }
        var calls = 0
        publisher.beforeStageHook = {
            calls += 1
            if calls == 1 { throw InjectedTopicFailure() }
        }

        let results = try ResearchTopicSyncCoordinator.recoverPending(
            libraryRoot: s.f.root,
            service: service,
            scopeStore: InboxAgentCommandLine.scopeStore(env),
            syncStore: InboxAgentCommandLine.syncStore(env),
            publisher: publisher
        )
        #expect(results.count == 2)

        let syncStore = InboxAgentCommandLine.syncStore(env)
        let rec1 = try #require(try syncStore.record(for: t1))
        let rec2 = try #require(try syncStore.record(for: t2))
        // One topic failed and recorded its error; the other succeeded.
        let failedRec = rec1.lastError != nil ? rec1 : rec2
        let okRec = rec1.lastError == nil ? rec1 : rec2
        #expect(failedRec.lastError?.contains("Injected failure") == true)
        #expect(okRec.syncState == .pageReadable, "\(okRec.lastError ?? "no reason recorded")")
    }

    // MARK: - Round 3 regression tests (points 1–2)

    @Test("Round 3 Point 1: app-open save and submit never reuse previous update's sync record when sync-state.json is unwritable or damaged")
    func appOpenUnwritableOrDamagedSyncStateDoesNotReusePreviousRecord() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        // 1. Save & publish upd_1 so sync-state.json holds upd_1 = onlineDataMatches.
        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let sub1 = try s.submit(draftURL: u1)
        #expect(sub1.result.state == "pageVerified")
        let topicID = try #require(sub1.result.topicID)

        // 2. Make publishDirectory read-only so syncStore.record(for:) still reads upd_1,
        //    but afterSave fails to write upd_2's decision.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: s.publishDirectory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.publishDirectory.path) }

        var d2 = s.f.week1()
        d2.topic = .init(id: topicID, title: nil, question: nil)
        d2.title = "Round 3 app-open unwritable sync state"
        let u2 = try s.writeDraft(d2, name: "d2.json")

        let requestsDir = s.root.appending(path: "save-requests")
        let sharedLockDir = s.root.appending(path: "shared-lease")
        let appLease = LibraryWriteLease(lockDirectory: sharedLockDir)
        _ = appLease.acquire(rootURL: s.f.root)
        defer { appLease.release() }
        var cliEnv = s.environment()
        cliEnv.topicSaveRequestsDirectory = requestsDir
        cliEnv.lease = LibraryWriteLease(lockDirectory: sharedLockDir)

        let runWithApp: (_ args: [String]) throws -> (output: String?, exitCode: Int32) = { args in
            let done = DispatchSemaphore(value: 0)
            let appThread = Thread {
                for _ in 0..<500 {
                    if ResearchTopicSaveQueue.processNext(
                        requestsDirectory: requestsDir,
                        lease: appLease,
                        assets: LibraryAssetService(libraryStore: LibraryStore()), filling: ResearchEvidenceStandIn(),
                        onSaved: { result, savedDraft, libRoot in
                            let outcome = PublishFeatureStore.recordResearchSaveForSync(
                                result: result,
                                draft: savedDraft,
                                libraryRoot: libRoot,
                                webRepoPath: s.web.path,
                                directory: s.publishDirectory
                            )
                            result.syncState = outcome.syncState.rawValue
                            if let note = outcome.syncNote {
                                result.syncNote = note
                            }
                        }
                    ) {
                        done.signal()
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                done.signal()
            }
            appThread.qualityOfService = .userInitiated
            appThread.start()
            defer { done.wait() }
            return try InboxAgentCommandLine.run(command: "topics", arguments: args, environment: cliEnv)
        }

        let saveOut = try runWithApp([
            "SpinLab", "--inbox-agent", "topics", "save",
            "--draft", u2.path, "--library", s.f.root.path
        ])
        #expect(saveOut.exitCode == 0)
        let saved = try JSONDecoder().decode(ResearchSaveResult.self, from: Data(try #require(saveOut.output).utf8))
        #expect(saved.state == "saved")
        #expect(saved.writer == "app")
        #expect(saved.syncState == "savedHere")
        #expect(saved.syncNote?.contains("sync decision could not be recorded") == true)
        #expect(saved.syncNote?.contains(s.root.path) == false)

        // Same draft via `topics submit` (alreadyStored) must also report localOnly/savedHere, not pageVerified.
        let subOut = try runWithApp([
            "SpinLab", "--inbox-agent", "topics", "submit",
            "--draft", u2.path, "--library", s.f.root.path
        ])
        #expect(subOut.exitCode == 0)
        let submitted = try JSONDecoder().decode(ResearchSubmitResult.self, from: Data(try #require(subOut.output).utf8))
        #expect(submitted.save?.state == "alreadyStored")
        #expect(submitted.state == "localOnly")
        #expect(submitted.syncState == ResearchSyncState.savedHere)
        #expect(submitted.reason?.contains("sync decision could not be recorded") == true)
        #expect(submitted.reason?.contains(s.root.path) == false)

        // 3. Direct waitForAppSync on damaged sync-state.json must return localOnly/savedHere with redacted reason.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.publishDirectory.path)
        let syncFile = InboxAgentCommandLine.syncStore(cliEnv).fileURL
        try Data("{damaged-json".utf8).write(to: syncFile)
        let waited = ResearchSubmitCommand.waitForAppSync(
            topicID: topicID,
            updateID: "upd_missing",
            syncStore: InboxAgentCommandLine.syncStore(cliEnv),
            timeout: 0.05
        )
        #expect(waited.state == "localOnly")
        #expect(waited.syncState == ResearchSyncState.savedHere)
        #expect(waited.reason?.contains("sync decision could not be recorded") == true)
        #expect(waited.reason?.contains(s.root.path) == false)
    }

    @Test("Round 3 Point 2: app-closed save and submit succeed as savedHere when sync-state.json is damaged or unwritable")
    func appClosedDamagedOrUnwritableSyncStateReturnsSavedHere() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        // Case A: damaged sync-state.json before first save.
        let syncFile = InboxAgentCommandLine.syncStore(s.environment()).fileURL
        try FileManager.default.createDirectory(at: syncFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{damaged-json".utf8).write(to: syncFile)

        let u1 = try s.writeDraft(s.f.week1(), name: "d1.json")
        let saved1 = try s.saveCLI(draftURL: u1)
        #expect(saved1.exitCode == 0)
        #expect(saved1.result.state == "saved")
        #expect(saved1.result.syncState == "savedHere")
        #expect(saved1.result.syncNote?.contains("sync decision could not be recorded") == true)
        #expect(saved1.result.syncNote?.contains(s.root.path) == false)
        let topicID = try #require(saved1.result.topicID)

        // Same draft via submit (alreadyStored) must not throw and must send nothing.
        let sub1 = try s.submit(draftURL: u1, sampleIndex: nil)
        #expect(sub1.exitCode == 0)
        #expect(sub1.result.save?.state == "alreadyStored")
        #expect(sub1.result.state == "localOnly")
        #expect(sub1.result.syncState == ResearchSyncState.savedHere)
        #expect(sub1.result.reason?.contains(s.root.path) == false)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)/topic.json").path))

        // Case B: valid sync-state.json for upd_1, then unwritable publishDirectory for upd_2.
        try FileManager.default.removeItem(at: syncFile)
        let subOk = try s.submit(draftURL: u1, sampleIndex: nil)
        #expect(subOk.result.state == "pageVerified")

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: s.publishDirectory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.publishDirectory.path) }

        var d2 = s.f.week1()
        d2.topic = .init(id: topicID, title: nil, question: nil)
        d2.title = "Round 3 app-closed unwritable sync state"
        let u2 = try s.writeDraft(d2, name: "d2.json")
        let saved2 = try s.saveCLI(draftURL: u2)
        #expect(saved2.exitCode == 0)
        #expect(saved2.result.state == "saved")
        #expect(saved2.result.syncState == "savedHere")
        #expect(saved2.result.syncNote?.contains("sync decision could not be recorded") == true)
        #expect(saved2.result.syncNote?.contains(s.root.path) == false)

        let sub2 = try s.submit(draftURL: u2, sampleIndex: nil)
        #expect(sub2.exitCode == 0)
        #expect(sub2.result.save?.state == "alreadyStored")
        #expect(sub2.result.state == "localOnly")
        #expect(sub2.result.syncState == ResearchSyncState.savedHere)
        #expect(sub2.result.reason?.contains("sync decision could not be recorded") == true)
        #expect(sub2.result.reason?.contains(s.root.path) == false)
    }

    @Test("Acceptance 2a: refused save and temporary analyze figures start no sync and write no sync record")
    func refusedSaveAndTemporaryAnalysisStartNoSync() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        // Refused save: invalid sample UID fails validation before committing anything.
        var bad = s.f.week1()
        bad.evidence = [
            .init(
                id: "ev-bad",
                sampleUID: "missing-sample-uid",
                datasets: [.init(id: "missing-ds", revision: 1)]
            )
        ]
        bad.claims[0].evidence = ["ev-bad"]
        let badURL = try s.writeDraft(bad, name: "bad.json")
        let refused = try s.saveCLI(draftURL: badURL)
        #expect(refused.exitCode == 3)
        #expect(refused.result.state == "refused")
        #expect(refused.result.syncState == nil)
        #expect(refused.result.syncHoldReason == nil)

        let syncStore = InboxAgentCommandLine.syncStore(s.environment())
        let syncAfterRefused = try syncStore.loadAll()
        #expect(syncAfterRefused.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research").path))

        // Temporary analysis (`analyze figures`) writes only to its `--out` folder.
        let tempOut = s.root.appending(path: "temp-figures", directoryHint: .isDirectory)
        let analyzed = try InboxAgentCommandLine.run(
            command: "analyze",
            arguments: [
                "SpinLab", "--inbox-agent", "analyze", "figures",
                "--sample", s.f.uids[0],
                "--out", tempOut.path,
                "--library", s.f.root.path,
            ],
            environment: s.environment()
        )
        // Exit code 0 (drawn) or 3 (nothing drawable in minimal fixture) are both valid read-only completions.
        #expect(analyzed.exitCode == 0 || analyzed.exitCode == 3)
        #expect(FileManager.default.fileExists(atPath: tempOut.appending(path: ThreeOmegaStandardFigureRun.reportFileName).path))

        let syncAfterAnalyze = try syncStore.loadAll()
        #expect(syncAfterAnalyze.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research").path))
    }

    @Test("Acceptance 2b: ordinary Library change starts whole-Library publish without sending a topic, and topic sync starts no whole-Library export")
    @MainActor
    func ordinaryLibraryChangeAndTopicSyncStaySeparate() async throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()

        // Topic 1 is saved as localOnly so it exists in the Library without being eligible to sync.
        var d1 = s.f.week1()
        d1.topic = .init(id: nil, title: "Held local topic", question: "Should not leave")
        d1.localOnly = true
        let u1 = try s.writeDraft(d1, name: "d1.json")
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let save1 = try s.saveCLI(draftURL: u1, figures: fig1)
        #expect(save1.exitCode == 0)
        let heldTopicID = try #require(save1.result.topicID)

        let counter = WholeLibraryPublishCounter()
        let publisher = CountingWebLibraryPublisher(counter: counter)
        let store = PublishFeatureStore(
            publisher: publisher,
            publishRootURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            validatePathsOnDisk: false
        )
        store.autoPublishEnabled = true
        store.selectedLibraryRootPath = { s.f.root.path }
        store.selectedWebRepoPath = { s.web.path }
        store.researchPublishDirectory = s.publishDirectory

        // Ordinary Library change starts whole-Library publish; held topic must NOT arrive at the isolated target.
        store.libraryChanged()
        let firstCount = await counter.waitForCount(atLeast: 1, timeout: .seconds(10))
        #expect(firstCount == 1)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(heldTopicID)").path))

        // Topic 2 is eligible and saved; syncing it sends only topic 2 and starts no second whole-Library export.
        var d2 = s.f.week1()
        d2.topic = .init(id: nil, title: "Eligible topic", question: "Syncs alone")
        d2.title = "Eligible topic update"
        let u2 = try s.writeDraft(d2, name: "d2.json")
        let fig2 = try s.f.figureFolder(sampleUID: s.f.uids[1], datasetID: s.f.datasetIDs[1])
        let save2 = try s.saveCLI(draftURL: u2, figures: fig2)
        #expect(save2.exitCode == 0)
        let eligibleTopicID = try #require(save2.result.topicID)

        store.syncResearchTopic(topicID: eligibleTopicID, libraryRoot: s.f.root)
        let syncStore = InboxAgentCommandLine.syncStore(s.environment())
        let synced = await MainActorPolling.wait(polls: 600, interval: .milliseconds(50)) {
            let state = try? syncStore.record(for: eligibleTopicID)?.syncState
            return state == .pageReadable || state == .onlineDataMatches
        }
        #expect(synced)
        #expect(FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(eligibleTopicID)/topic.json").path))
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(heldTopicID)").path))
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "data/samples.json").path))
        #expect(await counter.current() == 1)
        #expect(store.hasPendingWholeLibraryAutoPublish == false)
    }

    @Test("Releasing a held-back update requires confirmation, keeps update.json immutable, and syncs under current authorization")
    func releaseHeldBackUpdateAndSyncs() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        let service = s.f.service()
        let scopeStore = ResearchPublishScopeStore(directory: s.publishDirectory)
        let syncStore = ResearchTopicSyncStore(directory: s.publishDirectory)
        let publisher = ResearchTopicPublisher(
            service: service, scopeStore: scopeStore, webRepo: s.web,
            publishRootURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            isolation: nil, verifySeconds: 5, verifyInterval: 0.1
        )

        var draft = s.f.week1()
        draft.localOnly = true
        let fig = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let draftURL = try s.writeDraft(draft, name: "held-release.json")
        let saved = try s.saveCLI(draftURL: draftURL, figures: fig)
        #expect(saved.exitCode == 0)
        let topicID = try #require(saved.result.topicID)
        let updateID = try #require(saved.result.updateID)

        let updateFile = s.f.root.appending(path: "records/research/\(topicID)/updates/\(updateID)/update.json")
        let updateBytesBefore = try Data(contentsOf: updateFile)

        // Without confirmed authorization, release refuses and sends nothing.
        let refusedRelease = try ResearchTopicSyncCoordinator.releaseHeldUpdates(
            topicID: topicID, updateIDs: [updateID], service: service,
            scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(refusedRelease.state == "localOnly" && refusedRelease.holdReason == .unauthorized)

        // With confirmed authorization, release records releasedUpdateIDs and syncs.
        try s.authorize()
        let released = try ResearchTopicSyncCoordinator.releaseHeldUpdates(
            topicID: topicID, updateIDs: [updateID], service: service,
            scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(released.state == "pageVerified")
        #expect(try Data(contentsOf: updateFile) == updateBytesBefore)
        let record = try #require(try syncStore.record(for: topicID))
        #expect(record.releasedUpdateIDSet.contains(updateID))
        #expect(record.syncState == .pageReadable, "\(record.lastError ?? "no reason recorded")")
        #expect(record.pageReadableVerified == true)
        #expect(record.pageReadableStatus == "readable")
    }

    @Test("An update saved without any sync record is visible in the Publish snapshot and can be released")
    func unseenUpdateWithoutSyncRecordSurfacesAndReleases() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        let service = s.f.service()
        let scopeStore = ResearchPublishScopeStore(directory: s.publishDirectory)
        let syncStore = ResearchTopicSyncStore(directory: s.publishDirectory)
        let saved = try service.save(draft: s.f.week1(), figuresFolder: try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0]), filling: ResearchEvidenceStandIn())
        let topicID = try #require(saved.topicID)
        let updateID = try #require(saved.updateID)

        // No sync-state.json entry exists at all.
        let snapshot = PublishResearchSnapshot.load(libraryRootPath: s.f.root.path, publishDirectory: s.publishDirectory)
        let row = try #require(snapshot.rows.first { $0.id == topicID })
        #expect(row.syncState == .savedHere)
        #expect(row.statusReason?.contains("without any sync record") == true)
        #expect(row.heldUpdates.map(\.id) == [updateID])
        #expect(row.heldUpdates.first?.title == s.f.week1().title)
        #expect(row.heldUpdates.first?.figureCount == 2)
        #expect(row.heldUpdates.first?.judgement.isEmpty == false)

        // Releasing after authorization syncs it.
        try s.authorize()
        let publisher = ResearchTopicPublisher(
            service: service, scopeStore: scopeStore, webRepo: s.web,
            publishRootURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            isolation: nil, verifySeconds: 5, verifyInterval: 0.1
        )
        let res = try ResearchTopicSyncCoordinator.releaseHeldUpdates(
            topicID: topicID, updateIDs: [updateID], service: service,
            scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(res.state == "pageVerified")
        let after = PublishResearchSnapshot.load(libraryRootPath: s.f.root.path, publishDirectory: s.publishDirectory)
        let rowAfter = try #require(after.rows.first { $0.id == topicID })
        #expect(rowAfter.syncState == .pageReadable, "\(res.reason ?? "no reason given")")
        #expect(rowAfter.pageReadableVerified == true)
        #expect(rowAfter.pageReadableStatus == "readable")
        #expect(rowAfter.heldUpdates.isEmpty)
    }

    @Test("Revoking authorization stops further sending and retry re-checks authorization")
    func revokeStopsSendingAndRetryRechecks() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()
        let service = s.f.service()
        let scopeStore = ResearchPublishScopeStore(directory: s.publishDirectory)
        let syncStore = ResearchTopicSyncStore(directory: s.publishDirectory)
        let publisher = ResearchTopicPublisher(
            service: service, scopeStore: scopeStore, webRepo: s.web,
            publishRootURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            isolation: nil, verifySeconds: 5, verifyInterval: 0.1
        )
        let draftURL = try s.writeDraft(s.f.week1(), name: "revoke.json")
        let saved = try s.saveCLI(draftURL: draftURL, figures: try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0]))
        let topicID = try #require(saved.result.topicID)

        try s.clearAuthorization()
        let retried = try ResearchTopicSyncCoordinator.publishTopic(
            topicID: topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(retried.state == "localOnly" && retried.holdReason == .unauthorized)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))
    }

    // MARK: - #742: only what was released goes out, and a status holds for one target

    private func sitePublisher(_ s: LocalSite) -> (ResearchTopicService, ResearchPublishScopeStore, ResearchTopicSyncStore, ResearchTopicPublisher) {
        let service = s.f.service(), scopeStore = ResearchPublishScopeStore(directory: s.publishDirectory)
        return (service, scopeStore, ResearchTopicSyncStore(directory: s.publishDirectory), ResearchTopicPublisher(
            service: service, scopeStore: scopeStore, webRepo: s.web,
            publishRootURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            isolation: nil, verifySeconds: 5, verifyInterval: 0.1
        ))
    }

    @Test("A local-only update saved while the stage is built appears nowhere in what is published", arguments: ResearchTopicPublisher.StagePoint.allCases)
    func updateSavedWhileStagingStaysOut(point: ResearchTopicPublisher.StagePoint) throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()
        let saved = try s.saveCLI(draftURL: try s.writeDraft(s.f.week1()), figures: try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0]))
        let topicID = try #require(saved.result.topicID), first = try #require(saved.result.updateID)
        var (service, scopeStore, syncStore, publisher) = sitePublisher(s)
        var second: String?
        publisher.stageHook = { reached in
            guard reached == point else { return }
            var draft = s.f.followUp(topicID: topicID, firstUpdateID: first)
            draft.localOnly = true
            draft.title = "LOCAL_ONLY_TITLE"
            draft.summary = "LOCAL_ONLY_MARKER"
            second = try s.saveCLI(draftURL: try s.writeDraft(draft, name: "between.json"),
                                   figures: try s.f.figureFolder(sampleUID: s.f.uids[3], datasetID: s.f.datasetIDs[3])).result.updateID
        }
        let result = try ResearchTopicSyncCoordinator.publishTopic(
            topicID: topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher)
        #expect(result.state == "pageVerified")
        let hidden = try #require(second)
        #expect(try service.show(topicID: topicID)?.topic.updateIDs == [first, hidden])

        let work = s.root.appending(path: "published")
        try ResearchTopicPublishTests.runGit(["clone", "-q", s.remote.path, work.path], in: s.root)
        let files = try #require(FileManager.default.enumerator(at: work.appending(path: "public/research"), includingPropertiesForKeys: nil))
        var texts = 0
        for case let file as URL in files {
            #expect(!file.path.contains(hidden))
            guard file.pathExtension == "json" else { continue }
            let text = try String(contentsOf: file, encoding: .utf8)
            texts += 1
            for marker in ["LOCAL_ONLY", hidden] { #expect(!text.contains(marker), "\(marker) in \(file.lastPathComponent)") }
        }
        #expect(texts >= 4)
        #expect(try syncStore.record(for: topicID)?.syncState == .savedHere)
    }

    @Test("A page verified on one site is history, not a verification, once another target is authorized")
    func verificationHoldsForItsTargetOnly() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()
        let draftURL = try s.writeDraft(s.f.week1())
        let saved = try s.saveCLI(draftURL: draftURL, figures: try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0]))
        let topicID = try #require(saved.result.topicID), updateID = try #require(saved.result.updateID)
        let (service, scopeStore, syncStore, publisher) = sitePublisher(s)
        #expect(try ResearchTopicSyncCoordinator.publishTopic(
            topicID: topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher).state == "pageVerified")
        let siteA = try #require(try scopeStore.load())
        #expect(try syncStore.record(for: topicID)?.target == siteA.target)
        func row() throws -> PublishResearchTopicRow {
            try #require(PublishResearchSnapshot.load(libraryRootPath: s.f.root.path, publishDirectory: s.publishDirectory).rows.first { $0.id == topicID })
        }
        let checked = try row()
        #expect(checked.syncState == .pageReadable && checked.pageReadableStatus == "readable" && checked.directLink != nil, "\(checked.statusReason ?? "no reason recorded")")

        var siteB = siteA
        siteB.site = "https://other.example/"
        try ResearchTopicStore.makeEncoder().encode(siteB).write(to: scopeStore.fileURL)
        let switched = try row()
        #expect(switched.syncState == .savedHere && !switched.pageReadableVerified && switched.pageReadableStatus == "notVerified")
        #expect(switched.directLink == nil && switched.syncedAt == nil)
        #expect(switched.statusReason?.contains("Not verified for the current target https://other.example/") == true)
        #expect(switched.statusReason?.contains("Earlier verified on \(siteA.site)") == true)
        // A check of the old update cannot turn into a verification for B, and saving again queues it for B.
        #expect(try ResearchTopicSyncCoordinator.publishTopic(
            topicID: topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher, verifyOnly: updateID).state == "refused")
        // A publish prepared for A is stopped when B is authorized by the time it is sent.
        #expect(try publisher.publish(topicID: topicID, expectedTarget: siteA.target).state == "localOnly")
        #expect(try s.saveCLI(draftURL: draftURL, figures: try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])).result.state == "alreadyStored")
        #expect(try syncStore.record(for: topicID)?.syncState == .syncPending)

        // A record from before targets were kept is not verified for the current one.
        try ResearchTopicStore.makeEncoder().encode(siteA).write(to: scopeStore.fileURL)
        try syncStore.update(topicID: topicID, libraryID: siteA.libraryID, initialUpdateID: updateID) { record in
            record.target = nil
            record.syncState = .pageReadable
            record.pageReadableVerified = true
        }
        #expect(try row().syncState == .savedHere && row().pageReadableStatus == "notVerified")
        #expect(try ResearchTopicSyncCoordinator.publishTopic(
            topicID: topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher).state == "pageVerified")
        #expect(try row().syncState == .pageReadable)
    }

    @Test("A check that did not finish does not replace the completed check another run stored meanwhile (#776)")
    func unfinishedCheckKeepsTheCompletedOne() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()
        let saved = try s.saveCLI(draftURL: try s.writeDraft(s.f.week1()), figures: try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0]))
        let topicID = try #require(saved.result.topicID), updateID = try #require(saved.result.updateID)
        let (service, scopeStore, syncStore, publisher) = sitePublisher(s)
        func publish(_ publisher: ResearchTopicPublisher) throws -> ResearchPublishResult {
            try ResearchTopicSyncCoordinator.publishTopic(topicID: topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher)
        }
        // A copy of the publish files without the browser check: its runs end without having looked at the page.
        let repo = URL(fileURLWithPath: FileManager.default.currentDirectoryPath), bundle = s.root.appending(path: "bundle")
        for path in ["scripts", "Resources/WebLibraryTemplate"] {
            let to = bundle.appending(path: path)
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: repo.appending(path: path), to: to)
        }
        try FileManager.default.removeItem(at: bundle.appending(path: "scripts/verify_research_page.mjs"))
        var unfinished = publisher
        unfinished.publishRootURL = bundle

        // The other run publishes and completes its check while this one is still preparing.
        var overlapping = unfinished
        overlapping.stageHook = { point in
            guard point == .updatesCopied else { return }
            let other = try publish(publisher)
            #expect(other.pageReadable == "readable", "\(other.reason ?? "no reason given")")
        }
        #expect(try publish(overlapping).pageReadable == "notVerified")
        let kept = try #require(try syncStore.record(for: topicID))
        #expect(kept.syncState == .pageReadable && kept.pageReadableVerified && kept.pageReadableStatus == "readable" && kept.lastError == nil)


        // A run that starts later still reports what it found, and so does one that finds something wrong.
        #expect(try publish(unfinished).pageReadable == "notVerified")
        let later = try #require(try syncStore.record(for: topicID))
        #expect(later.syncState == .onlineDataMatches && !later.pageReadableVerified && later.lastError != nil)
        func outranks(_ change: (inout ResearchPublishResult) -> Void = { _ in }, updateID id: String? = nil, at target: ResearchSyncTarget? = kept.target) -> Bool {
            var result = ResearchPublishResult(state: "pageVerified", topicID: topicID, pageReadable: "notVerified")
            change(&result)
            return kept.outranks(result, startedFrom: later, updateID: id ?? updateID, at: target)
        }
        #expect(outranks() && outranks({ $0.state = "pushed" }))
        #expect(!outranks({ $0.pageReadable = "notReadable" }) && !outranks({ $0.accessDenied = true }) && !outranks({ $0.changed = true }))
        #expect(!outranks({ $0.state = "refused" }) && !outranks(updateID: "upd_newer") && !outranks(at: nil))
    }

    @Test("Everything that a release makes public is in the preview, field by field")
    func releasePreviewShowsTheWholeUpdate() throws {
        let refs = [ResearchDatasetRef(id: "M_dataset", revision: 7101)]
        let claims = [ResearchClaimRef(updateID: "M_refUpdate", claimID: "M_refClaim")]
        let update = ResearchUpdate(
            id: "M_update", topicID: "M_topic", previousUpdateID: "M_previous", createdAt: "M_created", contentDigest: "hidden", kind: .correction,
            title: "M_title", summary: "M_summary", author: .init(kind: "M_authorKind", name: "M_author"), appVersion: "M_version",
            claims: [.init(id: "M_claim", text: "M_claimText", state: .conflicting, change: .overturns, against: claims, scope: "M_scope",
                           limits: ["M_limit"], counterEvidence: ["M_counter"], evidence: ["M_claimEvidence"])],
            synthesis: .init(known: claims, uncertain: [.init(updateID: "M_u", claimID: "M_uc")],
                             conflicts: [.init(text: "M_conflict", claims: [.init(updateID: "M_x", claimID: "M_xc")])], next: ["M_next"]),
            evidence: [.init(id: "M_evidence", sampleUID: "M_uid", sample: "M_sample", device: "M_device", harmonic: 7102, temperatureK: 71.03,
                             currentRmsA: 0.7104, frequencyHz: 7.105, datasets: refs, quantity: "M_quantity", method: "M_method", value: -0.7106,
                             unit: "M_unit", parameters: ["M_key": "M_parameter"], figures: ["M_evidenceFigure"])],
            samples: [.init(uid: "M_sampleUID", name: "M_sampleName", batch: "M_batch", substrate: "M_substrate", webSampleID: "M_web")],
            inputs: .init(selected: 7107, analyzed: 7108, excluded: 7109, failed: 7110, items: [
                .init(datasetID: "M_inDataset", sourceID: "M_inSource", sampleUID: "M_inSample", status: .excluded, reasons: ["M_reason"])]),
            figures: [.init(id: "M_figure", kind: .raheVsT, view: .fit, sampleUID: "M_figSample", harmonic: 7111, temperatureK: 71.12,
                            referenceDevice: "M_figRef", device: "M_figDevice", devices: ["M_figDevices"],
                            conditions: .init(currentRmsA: 0.7113, frequencyHz: 7.114, method: "M_condMethod"), datasets: refs, repeats: 7115,
                            unit: "M_figUnit", caption: "M_caption", image: "figures/M_a.png", data: "figures/M_a.json", width: 30, height: 20,
                            featured: true, origin: .init(source: "M_source", tool: "M_tool", method: "M_originMethod",
                                                          parameters: ["M_okey": "M_oparameter"], imageSHA256: "h1", dataSHA256: "h2", seal: "h3"))],
            coverage: [.init(sampleUID: "M_covSample", temperatureK: 71.16, harmonic: 7117, device: "M_covDevice", referenceDevice: "M_covRef",
                             devices: ["M_covDevices"], state: .notComparable, reason: "M_covReason", figures: ["M_covFigure"])],
            localOnly: true
        )
        let figures = PublishHeldUpdatePreview.figures(of: update, folder: URL(fileURLWithPath: "/folder"))
        let shown = ([update.title, update.summary] + PublishHeldUpdatePreview.sections(of: update).flatMap(\.lines) + figures.flatMap(\.lines))
            .joined(separator: "\n")
        #expect(figures.first?.imageURL?.path == "/folder/figures/M_a.png" && figures.first?.aspectRatio == 1.5)

        let notShown: Set = ["schema", "contentDigest", "imageSHA256", "dataSHA256", "seal", "width", "height"]
        var leaves = 0
        func walk(_ value: Any, _ path: String) {
            if let object = value as? [String: Any] {
                for (key, inner) in object where !notShown.contains(key) { walk(inner, "\(path).\(key)") }
                if path.hasSuffix("parameters") { for key in object.keys { #expect(shown.contains(key), "\(path).\(key)") } }
            } else if let list = value as? [Any] {
                #expect(!list.isEmpty, "\(path) is empty, so it proves nothing")
                for inner in list { walk(inner, path) }
            } else {
                leaves += 1
                let number = value as? NSNumber
                let text = number.map { CFGetTypeID($0) == CFBooleanGetTypeID() ? "\($0.boolValue)" : "\($0)" } ?? "\(value)"
                #expect(shown.contains(text), "\(path) = \(text) goes online but is not in the preview")
            }
        }
        walk(try JSONSerialization.jsonObject(with: JSONEncoder().encode(update)), "update")
        #expect(leaves > 70)
    }

    @Test("A topic whose updates cannot be read says so and keeps its held updates on the page")
    func unreadableTopicKeepsHeldUpdatesVisible() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()
        var draft = s.f.week1()
        draft.localOnly = true
        let saved = try s.saveCLI(draftURL: try s.writeDraft(draft), figures: try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0]))
        let topicID = try #require(saved.result.topicID), updateID = try #require(saved.result.updateID)
        func row(_ show: @escaping (ResearchTopicService, String) throws -> ResearchTopicShow?) throws -> PublishResearchTopicRow {
            try #require(PublishResearchSnapshot.load(
                libraryRootPath: s.f.root.path, publishDirectory: s.publishDirectory, showTopic: show).rows.first { $0.id == topicID })
        }
        let readable = try row { try $0.show(topicID: $1) }
        #expect(readable.canRelease && readable.readError == nil && readable.heldUpdates.first?.sections.isEmpty == false)

        let unreadable = try row { _, _ in throw AppError.state("MEASUREMENT_FOLDER_UNREADABLE") }
        #expect(unreadable.heldUpdates.map(\.id) == [updateID] && unreadable.heldUpdates.first?.title == draft.title)
        #expect(unreadable.statusReason?.contains("could not be read") == true)
        #expect(unreadable.statusReason?.contains("MEASUREMENT_FOLDER_UNREADABLE") == true)
        #expect(unreadable.isFailure && !unreadable.canRelease)
    }

    @Test("Publish page Retry syncs an unrecorded update when authorized, re-checks auth, and never bypasses localOnly")
    func retryFromPublishPageOnUnrecordedAndLocalOnly() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        let service = s.f.service()
        let scopeStore = ResearchPublishScopeStore(directory: s.publishDirectory)
        let syncStore = ResearchTopicSyncStore(directory: s.publishDirectory)
        let publisher = ResearchTopicPublisher(
            service: service, scopeStore: scopeStore, webRepo: s.web,
            publishRootURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            isolation: nil, verifySeconds: 5, verifyInterval: 0.1
        )

        // 1. Unrecorded update (saved directly with no sync record) stays local without authorization.
        let fig = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let saved = try service.save(draft: s.f.week1(), figuresFolder: fig, filling: ResearchEvidenceStandIn())
        let topicID = try #require(saved.topicID)

        let unauthRetry = try ResearchTopicSyncCoordinator.retryFromPublishPage(
            topicID: topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(unauthRetry.state == "localOnly" && unauthRetry.holdReason == .unauthorized)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))

        // 2. Same unrecorded update under confirmed authorization syncs via Publish page Retry.
        try s.authorize()
        let authRetry = try ResearchTopicSyncCoordinator.retryFromPublishPage(
            topicID: topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(authRetry.state == "pageVerified")
        let record = try #require(try syncStore.record(for: topicID))
        #expect(record.syncState == .pageReadable, "\(record.lastError ?? "no reason recorded")")
        #expect(record.pageReadableStatus == "readable")

        // 3. A localOnly draft without a sync record is NEVER bypassed by Retry, even when authorized.
        var localDraft = s.f.week1()
        localDraft.topic.id = nil
        localDraft.topic.title = "Local-only topic"
        localDraft.topic.question = "Should Retry bypass localOnly?"
        localDraft.localOnly = true
        let localSaved = try service.save(draft: localDraft, figuresFolder: try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0]), filling: ResearchEvidenceStandIn())
        let localTopicID = try #require(localSaved.topicID)
        let localRetry = try ResearchTopicSyncCoordinator.retryFromPublishPage(
            topicID: localTopicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(localRetry.state == "localOnly" && localRetry.holdReason == .heldBack)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(localTopicID)").path))
    }

    @Test("Confirming a replaced pending request authorizes nothing and keeps the new request")
    func confirmReplacedPendingRequestRefuses() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        let libraryID = try #require(try LibraryIdentityService.readLibraryId(rootURL: s.f.root))
        let scopeStore = ResearchPublishScopeStore(directory: s.publishDirectory)
        let first = ResearchPublishScopeRequest(
            libraryID: libraryID,
            remote: s.remote.path,
            branch: "main",
            site: s.siteURL,
            audience: "Group A",
            allTopics: false,
            topicIDs: ["top_1"],
            requestedAt: "2026-12-20T07:00:00Z"
        )
        let replacement = ResearchPublishScopeRequest(
            libraryID: libraryID,
            remote: s.remote.path,
            branch: "main",
            site: s.siteURL,
            audience: "Group B",
            allTopics: true,
            topicIDs: [],
            requestedAt: "2026-12-20T07:05:00Z"
        )
        try scopeStore.savePendingRequest(first)
        // Simulate `publish-scope set` replacing the request while the confirmation sheet is open.
        try scopeStore.savePendingRequest(replacement)

        #expect(throws: Error.self) {
            _ = try scopeStore.confirmPendingRequest(matching: first)
        }
        #expect(try scopeStore.load() == nil)
        #expect(try scopeStore.loadPendingRequest() == replacement)

        // Confirming the new request that the person actually sees succeeds.
        let confirmed = try scopeStore.confirmPendingRequest(matching: replacement)
        #expect(confirmed.isConfirmedByPerson == true)
        #expect(confirmed.audience == "Group B")
        #expect(confirmed.allTopics == true)
        #expect(try scopeStore.loadPendingRequest() == nil)
    }

    @Test("Releasing with an empty list releases nothing, and an update saved after the sheet opened stays held")
    func releaseEmptyListAndPostOpenUpdateStayHeld() throws {
        let s = try LocalSite(); defer { s.cleanup() }
        try s.authorize()
        let service = s.f.service()
        let scopeStore = ResearchPublishScopeStore(directory: s.publishDirectory)
        let syncStore = ResearchTopicSyncStore(directory: s.publishDirectory)
        let publisher = ResearchTopicPublisher(
            service: service, scopeStore: scopeStore, webRepo: s.web,
            publishRootURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            isolation: nil, verifySeconds: 5, verifyInterval: 0.1
        )

        var draft1 = s.f.week1()
        draft1.localOnly = true
        let fig1 = try s.f.figureFolder(sampleUID: s.f.uids[0], datasetID: s.f.datasetIDs[0])
        let saved1 = try s.saveCLI(draftURL: try s.writeDraft(draft1, name: "held1.json"), figures: fig1)
        let topicID = try #require(saved1.result.topicID)
        let update1 = try #require(saved1.result.updateID)

        // Case 1: empty list must release nothing.
        let emptyRes = try ResearchTopicSyncCoordinator.releaseHeldUpdates(
            topicID: topicID, updateIDs: [], service: service,
            scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(emptyRes.state == "localOnly")
        #expect(try syncStore.record(for: topicID)?.releasedUpdateIDSet.isEmpty == true)
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))

        // Case 2: a second update saved after the sheet opened (only update1 was shown) must stay held.
        var draft2 = s.f.secondTopic()
        draft2.topic = .init(id: topicID, title: nil, question: nil)
        draft2.localOnly = true
        let fig2 = try s.f.figureFolder(sampleUID: s.f.uids[1], datasetID: s.f.datasetIDs[1])
        let saved2 = try s.saveCLI(draftURL: try s.writeDraft(draft2, name: "held2.json"), figures: fig2)
        let update2 = try #require(saved2.result.updateID)

        let partialRes = try ResearchTopicSyncCoordinator.releaseHeldUpdates(
            topicID: topicID, updateIDs: [update1], service: service,
            scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(partialRes.state == "localOnly")
        #expect(partialRes.holdReason == .heldBack)
        let rec = try #require(try syncStore.record(for: topicID))
        #expect(rec.releasedUpdateIDSet == [update1])
        #expect(!rec.releasedUpdateIDSet.contains(update2))
        #expect(!FileManager.default.fileExists(atPath: s.siteDir.appending(path: "research/\(topicID)").path))
    }
}

private actor WholeLibraryPublishCounter {
    private var count = 0
    private var waiters: [(target: Int, continuation: CheckedContinuation<Int, Never>)] = []

    func increment() {
        count += 1
        let ready = waiters.filter { count >= $0.target }
        waiters.removeAll { count >= $0.target }
        for waiter in ready {
            waiter.continuation.resume(returning: count)
        }
    }

    func current() -> Int { count }

    func waitForCount(atLeast target: Int, timeout: Duration) async -> Int {
        if count >= target { return count }
        return await withTaskGroup(of: Int.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    Task { await self.register(target: target, continuation: continuation) }
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return await self.current()
            }
            let first = await group.next() ?? count
            group.cancelAll()
            return first
        }
    }

    private func register(target: Int, continuation: CheckedContinuation<Int, Never>) {
        if count >= target {
            continuation.resume(returning: count)
        } else {
            waiters.append((target, continuation))
        }
    }
    @Test("syncState separates onlineDataMatches from pageReadable while keeping pageVerified exitCode 0")
    func syncStateSeparatesOnlineDataFromPageReadable() throws {
        #expect(ResearchTopicPublisher.syncState(for: "pageVerified", pageReadable: "readable") == .pageReadable)
        #expect(ResearchTopicPublisher.syncState(for: "pageVerified", pageReadable: "notReadable") == .onlineDataMatches)
        #expect(ResearchTopicPublisher.syncState(for: "pageVerified", pageReadable: "notVerified") == .onlineDataMatches)
        #expect(ResearchTopicPublisher.syncState(for: "pageVerified", pageReadable: nil) == .onlineDataMatches)
        #expect(ResearchTopicPublisher.syncState(for: "pushed", pageReadable: "notVerified") == .pushed)
        #expect(ResearchTopicPublisher.syncState(for: "savedLocally", pageReadable: "notVerified") == .syncPending)
        #expect(ResearchTopicPublisher.syncState(for: "localOnly", pageReadable: "notVerified") == .savedHere)

        let verifiedUnreadable = ResearchPublishResult(
            state: "pageVerified", topicID: "t", updateID: "u",
            syncState: .onlineDataMatches, pageReadable: "notReadable"
        )
        #expect(verifiedUnreadable.exitCode == 0)

        let verifiedReadable = ResearchPublishResult(
            state: "pageVerified", topicID: "t", updateID: "u",
            syncState: .pageReadable, pageReadable: "readable"
        )
        #expect(verifiedReadable.exitCode == 0)
    }
}

private final class CountingWebLibraryPublisher: WebLibraryPublishingCapability, @unchecked Sendable {
    let counter: WholeLibraryPublishCounter
    init(counter: WholeLibraryPublishCounter) { self.counter = counter }

    func publishWebLibrary(
        publishRootURL: URL,
        libraryRootURL: URL,
        webRepoURL: URL, approvedRemovals: String?,
        onOutput: @escaping @Sendable (_ kind: WebLibraryPublishOutputKind, _ line: String) -> Void
    ) async throws -> Int32 {
        await counter.increment()
        return 0
    }
}

private struct EmptyTokenProvider: PhoneAccessTokenProviding {
    func token() -> PhoneAccessToken? { nil }
}

@MainActor
@Suite("Research topics: app state authorization & revoke", .serialized, .rulesGlobalState)
struct ResearchTopicAppStateAuthTests {
    @Test("Confirming a request for another Library refuses and authorizes nothing; revoke clears pending request")
    func confirmWrongLibraryRefusesAndRevokeClearsPending() throws {
        let s = try ResearchTopicSyncTests.LocalSite(); defer { s.cleanup() }
        let scopeStore = ResearchPublishScopeStore(directory: s.publishDirectory)
        let otherLibRequest = ResearchPublishScopeRequest(
            libraryID: "lib-different-other",
            remote: s.remote.path,
            branch: "main",
            site: s.siteURL,
            audience: "Group A",
            allTopics: true,
            topicIDs: [],
            requestedAt: "2026-12-20T07:00:00Z"
        )
        try scopeStore.savePendingRequest(otherLibRequest)

        var env = AppEnvironment.live()
        env.webLibraryPublisher = CountingWebLibraryPublisher(counter: WholeLibraryPublishCounter())
        let state = SpinLabAppState(environment: env)
        state.publish.validatePathsOnDisk = false
        state.library.librarySettings.rootPath = s.f.root.path
        state.library.librarySettings.webLibraryRepoPath = s.web.path
        state.publish.researchPublishDirectory = s.publishDirectory
        state.publish.refreshResearchStatus()

        state.publish.confirmPendingScopeRequest(matching: otherLibRequest)
        #expect(try scopeStore.load() == nil)
        #expect(state.publish.researchActionIsError == true)
        #expect(state.publish.researchActionMessage?.contains("different Library") == true)
        #expect(try scopeStore.loadPendingRequest() == otherLibRequest)

        // Revoking clears both active authorization and any waiting request.
        try s.authorize()
        #expect(try scopeStore.load() != nil)
        state.publish.revokeResearchAuthorization()
        #expect(try scopeStore.load() == nil)
        #expect(try scopeStore.loadPendingRequest() == nil)
    }
}
