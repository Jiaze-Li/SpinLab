import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// #666 part F: the authorization record and the `topics publish` command, against a local bare repository as the remote.
/// (The scripted end-to-end run with a local site and real Chrome is `scripts/tests/test_publish_research_topics.py`.)
@Suite("Research topics: scoped publish")
struct ResearchTopicPublishTests {
    /// A Library with one saved topic, a web checkout cloned from a local bare remote, and an authorization folder.
    struct World {
        let f: ResearchTopicFixture
        let root: URL
        let remote: URL
        let web: URL
        let publishDirectory: URL
        let settings: LibrarySettingsStore
        let topicID: String
        let updateID: String

        static func make() throws -> World {
            let f = try ResearchTopicFixture.make(samples: 10)
            let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Publish_\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let remote = root.appending(path: "remote.git"), web = root.appending(path: "web")
            try git(["init", "--bare", "-b", "main", remote.path], in: root)
            try git(["clone", "-q", remote.path, web.path], in: root)
            try git(["checkout", "-q", "-B", "main"], in: web)
            try Data("hello".utf8).write(to: web.appending(path: "index.html"))
            try git(["add", "-A"], in: web)
            try git(["commit", "-q", "-m", "Seed"], in: web)
            try git(["push", "-q", "-u", "origin", "main"], in: web)
            let settings = LibrarySettingsStore(settingsURL: root.appending(path: "settings/library_settings.json"))
            var value = settings.load()
            value.webLibraryRepoPath = web.path
            try settings.save(value)

            let saved = try f.service().save(draft: f.week1(), figuresFolder: try f.figureFolder(sampleUID: f.uids[0], datasetID: f.datasetIDs[0]), filling: ResearchEvidenceStandIn())
            let identity = f.root.appending(path: LibraryIdentityService.relativePath)
            try FileManager.default.createDirectory(at: identity.deletingLastPathComponent(), withIntermediateDirectories: true)
            let id = "lib-\(UUID().uuidString.lowercased())"
            try JSONEncoder().encode(LibraryIdentityRecord(schemaVersion: 1, libraryId: id, createdAt: "2026-01-01T00:00:00Z")).write(to: identity)
            let publishDirectory = root.appending(path: "publish")
            let topicID = try #require(saved.topicID)
            let updateID = try #require(saved.updateID)
            try ResearchTopicSyncStore(directory: publishDirectory).update(topicID: topicID, libraryID: id, initialUpdateID: updateID) { rec in
                rec.eligibleUpdateIDs = [updateID]
                rec.syncState = .syncPending
                rec.pendingUpdateID = updateID
            }
            return World(f: f, root: root, remote: remote, web: web, publishDirectory: publishDirectory, settings: settings,
                         topicID: topicID, updateID: updateID)
        }

        func cleanup() { f.cleanup(); try? FileManager.default.removeItem(at: root) }

        func environment(isolation: IsolatedLaunch.Configuration? = nil) -> InboxAgentCommandLine.Environment {
            var env = InboxAgentCommandLine.Environment()
            env.configureRules = { "seeded" }
            env.isolation = isolation
            env.lease = f.lease
            env.settingsStore = settings
            env.researchPublishDirectory = publishDirectory
            env.publishRootURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            env.researchPublishVerifySeconds = 0.5
            env.researchPublishVerifyInterval = 0.2
            return env
        }

        func run(_ words: [String], isolation: IsolatedLaunch.Configuration? = nil) throws -> (output: String?, exitCode: Int32) {
            try InboxAgentCommandLine.run(command: "topics", arguments: ["SpinLab", "--inbox-agent", "topics"] + words + ["--library", f.root.path],
                                          environment: environment(isolation: isolation))
        }

        func set(topics: String? = nil, remote: String? = nil, branch: String = "main", site: String = "http://127.0.0.1:9/") throws {
            let out = try run(["publish-scope", "set", "--remote", remote ?? self.remote.path, "--branch", branch, "--site", site,
                               "--audience", "Only the research group", "--topics", topics ?? topicID])
            #expect(out.exitCode == 0)
            let answer = try JSONDecoder().decode(InboxAgentCommandLine.PublishScopeAnswer.self, from: Data(try #require(out.output).utf8))
            #expect(answer.state == "pendingConfirmation")
            _ = try ResearchPublishScopeStore(directory: publishDirectory).confirmPendingRequest()
        }

        @discardableResult
        static func git(_ args: [String], in folder: URL) throws -> String { try ResearchTopicPublishTests.runGit(args, in: folder) }

        func remoteHead() throws -> String { try Self.git(["rev-parse", "main"], in: remote).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func runGit(_ args: [String], in folder: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-c", "user.name=t", "-c", "user.email=t@example.com"] + args
        process.currentDirectoryURL = folder
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        if process.terminationStatus != 0 { throw AppError.validation("git \(args.joined(separator: " ")) failed: \(text)") }
        return text
    }

    private func decode<T: Decodable>(_ type: T.Type, _ output: String?) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(try #require(output).utf8))
    }

    @Test("publish-scope set records the decision; show reports it; clear removes it; bad values and words are refused")
    func scopeRecord() throws {
        let w = try World.make(); defer { w.cleanup() }
        let none = try decode(InboxAgentCommandLine.PublishScopeAnswer.self, try w.run(["publish-scope", "show"]).output)
        #expect(none.state == "none")
        try w.set()
        let shown = try decode(InboxAgentCommandLine.PublishScopeAnswer.self, try w.run(["publish-scope", "show"]).output)
        #expect(shown.state == "authorized" && shown.libraryMatches == true)
        #expect(shown.scope?.topicIDs == [w.topicID] && shown.scope?.allTopics == false && shown.scope?.audience == "Only the research group")
        try w.set(topics: "all")
        #expect(try decode(InboxAgentCommandLine.PublishScopeAnswer.self, try w.run(["publish-scope", "show"]).output).scope?.allTopics == true)
        let cleared = try decode(InboxAgentCommandLine.PublishScopeAnswer.self, try w.run(["publish-scope", "clear"]).output)
        #expect(cleared.state == "cleared")
        #expect(try decode(InboxAgentCommandLine.PublishScopeAnswer.self, try w.run(["publish-scope", "show"]).output).state == "none")

        func refuses(_ words: [String]) -> Bool { (try? w.run(["publish-scope", "set"] + words)) == nil }
        let good = ["--remote", w.remote.path, "--branch", "main", "--site", "https://example.com/", "--audience", "group", "--topics", w.topicID]
        func with(_ name: String, _ value: String) -> [String] {
            var copy = good
            copy[copy.firstIndex(of: name)! + 1] = value
            return copy
        }
        #expect(!refuses(good))
        #expect(refuses(with("--remote", "https://user:secret@example.com/x.git")), "no password in a remote")
        #expect(refuses(with("--remote", "https://TOKEN@example.com/x.git")), "a token without a password is a sign-in part too")
        #expect(refuses(with("--remote", "HTTP://user@example.com/x.git")))
        #expect(!refuses(with("--remote", "ssh://git@example.com/x.git")), "ssh keeps its user")
        #expect(!refuses(with("--remote", "git@example.com:x/y.git")))
        #expect(refuses(with("--remote", "--upload-pack=evil")))
        #expect(refuses(with("--branch", "../x")))
        #expect(refuses(with("--site", "http://example.com/")), "plain http only for a local test site")
        #expect(refuses(with("--site", "https://user:pw@example.com/")))
        #expect(refuses(with("--topics", "top_does_not_exist")))
        #expect(refuses(Array(good.dropLast(2))), "every word is needed")
        #expect(refuses(good + ["--bogus", "x"]))
        #expect(throws: AppError.self) { _ = try w.run(["publish-scope", "widen"]) }
    }

    @Test("A stored figure whose picture was replaced is refused at publishing: nothing leaves, the remote does not move")
    func replacedStoredFigureIsNotPublished() throws {
        let w = try World.make(); defer { w.cleanup() }
        try w.set()
        let head = try w.remoteHead()
        let picture = w.f.root.appending(path: "records/research/\(w.topicID)/updates/\(w.updateID)/figures/fig_1.png")
        try ResearchFigureOriginTests.otherPNG.write(to: picture)
        let out = try w.run(["publish", "--topic", w.topicID])
        let result = try decode(ResearchPublishResult.self, out.output)
        #expect(out.exitCode == 3 && result.state == "refused", "\(result)")
        #expect(result.problems.contains { $0.contains("fig_1") })
        #expect(try w.remoteHead() == head)
    }

    @Test("A stored figure without an origin is refused at publishing with a plain reason; the update is still readable")
    func figureWithoutOriginIsNotPublished() throws {
        let w = try World.make(); defer { w.cleanup() }
        try w.set()
        let head = try w.remoteHead()
        let file = w.f.root.appending(path: "records/research/\(w.topicID)/updates/\(w.updateID)/update.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var figures = try #require(json["figures"] as? [[String: Any]])
        #expect(!figures.isEmpty)
        for index in figures.indices { figures[index].removeValue(forKey: "origin") }
        json["figures"] = figures
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let out = try w.run(["publish", "--topic", w.topicID])
        let result = try decode(ResearchPublishResult.self, out.output)
        #expect(out.exitCode == 3 && result.state == "refused", "\(result)")
        #expect(result.problems.contains { $0.contains("not drawn by SpinLab") })
        #expect(try w.remoteHead() == head)
    }

    @Test("Without a matching authorization nothing leaves the machine: localOnly, with the plain reason")
    func localOnlyCases() throws {
        let w = try World.make(); defer { w.cleanup() }
        let head = try w.remoteHead()
        func publish() throws -> ResearchPublishResult {
            let out = try w.run(["publish", "--topic", w.topicID])
            #expect(out.exitCode == 3)
            return try decode(ResearchPublishResult.self, out.output)
        }
        var result = try publish()
        #expect(result.state == "localOnly" && result.reason?.contains("No publish authorization") == true)

        try w.set(topics: "all")
        // another Library
        var scope = try #require(try ResearchPublishScopeStore(directory: w.publishDirectory).load())
        scope.libraryID = "some-other-library"
        try ResearchPublishScopeStore(directory: w.publishDirectory).save(scope)
        result = try publish()
        #expect(result.state == "localOnly" && result.reason?.contains("another Library") == true)

        // a topic the authorization does not name
        try w.set(topics: w.topicID)
        scope = try #require(try ResearchPublishScopeStore(directory: w.publishDirectory).load())
        scope.topicIDs = ["top_other"]
        try ResearchPublishScopeStore(directory: w.publishDirectory).save(scope)
        result = try publish()
        #expect(result.state == "localOnly" && result.reason?.contains("not covered") == true)

        // a remote and a branch that are not the checkout's
        let other = w.root.appending(path: "other.git")
        try World.git(["init", "--bare", "-b", "main", other.path], in: w.root)
        try w.set(remote: other.path)
        result = try publish()
        #expect(result.state == "localOnly" && result.reason?.contains("authorized remote") == true)
        try w.set(branch: "release")
        result = try publish()
        #expect(result.state == "localOnly" && result.reason?.contains("branch") == true)

        // no Web Repository
        try w.set()
        var settings = w.settings.load()
        settings.webLibraryRepoPath = nil
        try w.settings.save(settings)
        result = try publish()
        #expect(result.state == "localOnly" && result.reason?.contains("No Web Repository") == true)
        #expect(result.reason?.contains("Nothing left this machine") == true)
        #expect(try w.remoteHead() == head)
        let work = ResearchPublishScopeStore(directory: w.publishDirectory).workDirectory
        let cloned = ((try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? []).filter { $0.hasPrefix("clone-") }
        #expect(cloned.isEmpty, "nothing was cloned")
        #expect(throws: AppError.self) { _ = try w.run(["publish"]) }
    }

    @Test("An isolated launch can only authorize and use a repository and remote inside its own folders")
    func isolation() throws {
        let w = try World.make(); defer { w.cleanup() }
        let config = w.root.appending(path: "iso-config", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let isolation = IsolatedLaunch.Configuration(configDirectory: IsolatedLaunch.canonical(config), libraryRoot: IsolatedLaunch.canonical(w.f.root))
        let words = ["publish-scope", "set", "--branch", "main", "--site", "http://127.0.0.1:9/", "--audience", "g", "--topics", "all"]
        // the remote and the web repository are outside the isolated folders
        #expect(throws: AppError.self) { _ = try w.run(words + ["--remote", w.remote.path], isolation: isolation) }
        #expect(throws: AppError.self) { _ = try w.run(words + ["--remote", "https://example.com/x.git"], isolation: isolation) }
        #expect(throws: AppError.self) { _ = try w.run(["publish-scope", "set", "--remote", w.remote.path, "--branch", "main", "--site", "https://example.com/", "--audience", "g", "--topics", "all"], isolation: isolation) }
        // an authorization file written by hand does not widen it either
        try w.set()
        let out = try w.run(["publish", "--topic", w.topicID], isolation: isolation)
        let refused = try decode(ResearchPublishResult.self, out.output)
        #expect(out.exitCode == 3 && refused.reason?.contains("Isolated test mode") == true)
    }

    @Test("Publishing pushes this topic under public/research only, reports pushed while the site is not confirmed, and repeats without a new commit")
    func publishesAndRepeats() throws {
        let w = try World.make(); defer { w.cleanup() }
        try w.set()
        // work in the checkout that publishing must not touch
        try Data("uncommitted".utf8).write(to: w.web.appending(path: "notes.txt"))
        try Data("local".utf8).write(to: w.web.appending(path: "local.txt"))
        try World.git(["add", "local.txt"], in: w.web)
        try World.git(["commit", "-q", "-m", "Unpushed"], in: w.web)
        let checkoutBefore = try World.git(["status", "--porcelain=v2", "--branch"], in: w.web)
        let headBefore = try World.git(["rev-parse", "HEAD"], in: w.web)
        let before = try w.remoteHead()

        let out = try w.run(["publish", "--topic", w.topicID])
        let result = try decode(ResearchPublishResult.self, out.output)
        #expect(result.state == "pushed" && out.exitCode == 1, "no site is listening, so the page cannot be verified: \(result)")
        #expect(result.reason?.contains("not confirmed") == true && result.changed == true)
        #expect(result.updateID == w.updateID && result.topicLink == "http://127.0.0.1:9/topics.html?topic=\(w.topicID)")
        #expect(result.updateLink == "http://127.0.0.1:9/topics.html?topic=\(w.topicID)&update=\(w.updateID)")

        let changed = try World.git(["diff", "--name-only", before, "main"], in: w.remote).split(separator: "\n").map(String.init)
        let allowedPageFiles: Set<String> = [
            "public/topics.html", "public/topics.css", "public/topics-core.js", "public/topics-claims.js", "public/topics-screening.js",
            "public/topics-figures.js", "public/topics-harmonics.js", "public/topics-harmonics.css", "public/topics-news.js", "public/topics.js", "public/site-nav.js",
            "public/research-link.js", "public/research-plan.js", "public/op-crypto.js", "public/mobile-store.js", "public/styles.css", "public/sw.js", "public/_headers",
        ]
        #expect(!changed.isEmpty && changed.allSatisfy {
            $0 == "public/research/index.json" || $0.hasPrefix("public/research/\(w.topicID)/") || allowedPageFiles.contains($0)
        })
        #expect(result.pageUpgrade?.state == "upgraded")
        #expect(changed.contains("public/topics.html"))
        #expect(!changed.contains("public/index.html"))
        #expect(changed.contains("public/research/\(w.topicID)/status.json") && changed.contains("public/research/\(w.topicID)/updates/\(w.updateID)/figures/fig_1.png"))
        #expect(try World.git(["rev-list", "--count", "\(before)..main"], in: w.remote).trimmingCharacters(in: .whitespacesAndNewlines) == "1")
        #expect(try World.git(["status", "--porcelain=v2", "--branch"], in: w.web) == checkoutBefore)
        #expect(try World.git(["rev-parse", "HEAD"], in: w.web) == headBefore)

        // The published files are the Library's own, byte for byte.
        let stored = try Data(contentsOf: w.f.root.appending(path: "records/research/\(w.topicID)/updates/\(w.updateID)/update.json"))
        let shown = try World.git(["show", "main:public/research/\(w.topicID)/updates/\(w.updateID)/update.json"], in: w.remote)
        #expect(Data(shown.utf8) == stored)
        let status = try JSONDecoder().decode(ResearchTopicPublisher.WebStatus.self, from: Data(try World.git(["show", "main:public/research/\(w.topicID)/status.json"], in: w.remote).utf8))
        #expect(status.datasets.count == 10 && status.datasets.values.allSatisfy { $0.state == "current" })

        let head = try w.remoteHead()
        let again = try decode(ResearchPublishResult.self, try w.run(["publish", "--topic", w.topicID]).output)
        let headAfter = try w.remoteHead()
        #expect(again.changed == false && headAfter == head, "the same content makes no commit")
        let index = try World.git(["show", "main:public/research/index.json"], in: w.remote)
        #expect(index.components(separatedBy: "\"id\" : \"\(w.topicID)\"").count == 2 || index.components(separatedBy: "\"id\": \"\(w.topicID)\"").count == 2)
    }

    @Test("publish-scope set only leaves a waiting request; confirm-isolated refuses normal launches; legacy unconfirmed scope refuses to publish")
    func pendingRequestAndConfirmIsolated() throws {
        let w = try World.make(); defer { w.cleanup() }
        let setOut = try w.run(["publish-scope", "set", "--remote", w.remote.path, "--branch", "main", "--site", "http://127.0.0.1:9/",
                                "--audience", "Only the research group", "--topics", w.topicID])
        let pending = try decode(InboxAgentCommandLine.PublishScopeAnswer.self, setOut.output)
        #expect(setOut.exitCode == 0 && pending.state == "pendingConfirmation" && pending.scope == nil && pending.pendingRequest != nil)

        let shownPending = try decode(InboxAgentCommandLine.PublishScopeAnswer.self, try w.run(["publish-scope", "show"]).output)
        #expect(shownPending.state == "pendingConfirmation")

        // Normal launch refuses confirm-isolated.
        #expect(throws: AppError.self) {
            _ = try w.run(["publish-scope", "confirm-isolated"], isolation: nil)
        }

        // Before confirmation, nothing is sent by sync coordinator.
        let service = w.f.service()
        let scopeStore = ResearchPublishScopeStore(directory: w.publishDirectory)
        let syncStore = ResearchTopicSyncStore(directory: w.publishDirectory)
        let publisher = ResearchTopicPublisher(
            service: service, scopeStore: scopeStore, webRepo: w.web,
            publishRootURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            isolation: nil, verifySeconds: 0.5, verifyInterval: 0.2
        )
        let unauth = try ResearchTopicSyncCoordinator.publishTopic(
            topicID: w.topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(unauth.state == "localOnly" && unauth.holdReason == .unauthorized)

        // Legacy scope JSON without confirmedByPerson counts as unconfirmed.
        let legacyJSON = """
        {"schema":"spinlab.research-publish-scope/v1","libraryID":"\(try #require(try LibraryIdentityService.readLibraryId(rootURL: w.f.root)))","remote":"\(w.remote.path)","branch":"main","site":"http://127.0.0.1:9/","audience":"Group","allTopics":true,"topicIDs":[],"authorizedAt":"2026-01-01T00:00:00Z"}
        """
        try Data(legacyJSON.utf8).write(to: scopeStore.fileURL)
        let shownLegacy = try decode(InboxAgentCommandLine.PublishScopeAnswer.self, try w.run(["publish-scope", "show"]).output)
        #expect(shownLegacy.state == "unconfirmed")
        let refusedLegacy = try ResearchTopicSyncCoordinator.publishTopic(
            topicID: w.topicID, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher
        )
        #expect(refusedLegacy.state == "localOnly" && refusedLegacy.reason?.contains("not been confirmed") == true)

        // Widening an existing confirmed scope creates a new waiting request without modifying the active scope.
        try w.set(topics: w.topicID)
        let activeBefore = try scopeStore.load()
        _ = try w.run(["publish-scope", "set", "--remote", w.remote.path, "--branch", "main", "--site", "http://127.0.0.1:9/",
                       "--audience", "Only the research group", "--topics", "all"])
        let activeAfter = try scopeStore.load()
        #expect(activeAfter == activeBefore)
        #expect(try scopeStore.loadPendingRequest()?.allTopics == true)

        // confirm-isolated works when isolation is configured.
        let config = w.root.appending(path: "iso-cfg", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let isolation = IsolatedLaunch.Configuration(configDirectory: IsolatedLaunch.canonical(config), libraryRoot: IsolatedLaunch.canonical(w.f.root))
        let confirmedOut = try w.run(["publish-scope", "confirm-isolated"], isolation: isolation)
        let confirmed = try decode(InboxAgentCommandLine.PublishScopeAnswer.self, confirmedOut.output)
        #expect(confirmedOut.exitCode == 0 && confirmed.state == "authorized" && confirmed.scope?.isConfirmedByPerson == true && confirmed.scope?.allTopics == true)
        #expect(try scopeStore.loadPendingRequest() == nil)
    }

    @Test("status.json tells current, revised and missing Datasets apart")
    func statusMapping() {
        func row(_ id: String, _ used: Int, _ now: Int?, _ state: String, update: String = "u1") -> ResearchDatasetStatus {
            .init(state: state, updateID: update, evidenceID: "e", datasetID: id, usedRevision: used, currentRevision: now)
        }
        let status = ResearchTopicPublisher.status(from: [
            row("a", 1, 1, "current"), row("b", 1, 2, "revised"), row("b", 2, 2, "current", update: "u2"), row("c", 1, nil, "missing"),
        ], checkedAt: "2026-12-19T00:00:00Z")
        #expect(status.datasets["a"]?.state == "current")
        #expect(status.datasets["b"] == .init(usedRevisions: [1, 2], currentRevision: 2, state: "revised"))
        #expect(status.datasets["c"]?.state == "missing" && status.datasets["c"]?.currentRevision == nil)
    }
}
