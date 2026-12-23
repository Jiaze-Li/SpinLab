import Foundation
import SpinLabCore

/// What `topics publish` prints (#666 part F). `state` tells the stages apart:
/// `localOnly` (nothing left this machine: no authorization, or it does not match), `savedLocally` (the Library has the
/// topic; sending is unfinished: offline, rejected, interrupted), `pushed` (the remote has the commit; the site is not
/// confirmed), `pageVerified` (the site serves this update, compared by content digest), `refused` (a check failed).
struct ResearchPublishResult: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.research-publish/v1"
    var schema = ResearchPublishResult.schemaName
    var state: String
    var topicID: String?
    var updateID: String?
    var topicLink: String?
    var updateLink: String?
    var changed: Bool?
    var commit: String?
    var reason: String?
    var problems: [String] = []
    /// What this Mac lacks when running the same command again will not help (the publish helper, a system tool).
    var missing: String?
    var accessDenied: Bool? = nil
    /// Unified sync state (#710) and page-readability status (#711: `"readable"`, `"notReadable"`, `"notVerified"`).
    var syncState: ResearchSyncState? = nil
    var pageReadable: String? = nil
    /// Files changed by this publish commit (topic files + any upgraded research page files).
    var changedFiles: [String]? = nil
    /// Standalone research web page upgrade summary (#711).
    var pageUpgrade: PageUpgrade? = nil
    /// Where verification ran (#711): local rendering, isolated site, and real phone (not verified).
    var checkedWhere: CheckedWhere? = nil
    /// Structured reason when `state == "localOnly"`, so callers do not match words in `reason`.
    var holdReason: ResearchSyncHoldReason? = nil

    struct PageUpgrade: Codable, Equatable, Sendable {
        var state: String
        var localVersion: Int?
        var siteVersion: Int?
        var changedFiles: [String]? = nil
        var reason: String?
    }

    struct CheckedWhere: Codable, Equatable, Sendable {
        var localRendering: String
        var isolatedSite: String
        var realPhone: String
    }

    /// Exit code rule (backward-compatible with old callers):
    /// 0: online `update.json` matches SHA-256 (`pageVerified`); check `pageReadable` / `syncState` for rendered readability.
    /// 1: pushed to remote, online data not yet confirmed (`pushed`).
    /// 3: `localOnly`, `savedLocally`, or `refused`.
    var exitCode: Int32 { state == "pageVerified" ? 0 : state == "pushed" ? 1 : 3 }
}

/// Publishes one topic of a V2 Library to the authorized site. It reads the Library (no write lease), builds a stage
/// folder (the topic's files, `status.json` and its index entry) and hands it to the bundled `publish_research_topics.py`,
/// which works in a private clone of the authorized remote: the configured web checkout is never touched, so its
/// uncommitted files, staged files and unpushed commits are neither carried nor lost, and the whole-Library publish
/// (which works in that checkout) is not in its way. The two meet only at the remote, which never takes a forced push.
struct ResearchTopicPublisher {
    var service: ResearchTopicService
    var scopeStore: ResearchPublishScopeStore
    var webRepo: URL?
    var publishRootURL: URL
    var isolation: IsolatedLaunch.Configuration?
    var verifySeconds: Double = 60
    var verifyInterval: Double = 3
    var processTimeoutSeconds: Double = 300
    var fileManager: FileManager = .default
    var now: () -> Date = { Date() }
    var beforeStageHook: (() throws -> Void)? = nil
    /// Where a test may save something else while the stage is being built, to prove that it stays out of what is sent.
    enum StagePoint: CaseIterable, Sendable { case checked, updatesCopied }
    var stageHook: ((StagePoint) throws -> Void)? = nil

    private func localOnly(_ reason: String, topic: String) -> ResearchPublishResult {
        ResearchPublishResult(
            state: "localOnly",
            topicID: topic,
            reason: "\(reason) Nothing left this machine.",
            syncState: .savedHere,
            pageReadable: "notVerified"
        )
    }

    func publish(
        topicID: String, expectedUpdateIDs: [String]? = nil, expectedTarget: ResearchSyncTarget? = nil, verifyOnly: String? = nil
    ) throws -> ResearchPublishResult {
        if let reason = service.layoutRefusal() { return .init(state: "refused", topicID: topicID, reason: reason) }
        let scope: ResearchPublishScope?
        do { scope = try scopeStore.load() } catch {
            return localOnly("The publish authorization cannot be read (\(error.localizedDescription)).", topic: topicID)
        }
        guard let scope else {
            return localOnly("No publish authorization is recorded. Only the researcher can give one, with `topics publish-scope set`.", topic: topicID)
        }
        if let expectedTarget, scope.target != expectedTarget {
            return localOnly("The publish authorization changed while preparing to publish.", topic: topicID)
        }
        let libraryID: String?
        do { libraryID = try LibraryIdentityService.readLibraryId(rootURL: service.rootURL) } catch {
            return localOnly("This Library's identity cannot be read (\(error.localizedDescription)).", topic: topicID)
        }
        guard libraryID == scope.libraryID else {
            return localOnly("The authorization was given for another Library.", topic: topicID)
        }
        guard scope.covers(topicID: topicID) else {
            return localOnly("Topic \(topicID) is not covered by the authorization.", topic: topicID)
        }
        for problem in [ResearchPublishScopeRules.remoteProblem(scope.remote), ResearchPublishScopeRules.branchProblem(scope.branch),
                        ResearchPublishScopeRules.siteProblem(scope.site)] {
            if let problem { return localOnly("The recorded authorization is not usable: \(problem)", topic: topicID) }
        }
        guard let webRepo, !webRepo.path.isEmpty, fileManager.fileExists(atPath: webRepo.path) else {
            return localOnly("No Web Repository is set in SpinLab, or it does not exist.", topic: topicID)
        }
        if let problem = ResearchPublishScopeRules.isolationProblem(remote: scope.remote, site: scope.site, webRepo: webRepo, isolation: isolation) {
            return localOnly(problem, topic: topicID)
        }
        try beforeStageHook?()
        guard let shown = try service.show(topicID: topicID) else {
            return .init(state: "refused", topicID: topicID, reason: "Topic \(topicID) does not exist in this Library.", syncState: .savedHere, pageReadable: "notVerified")
        }
        if let expectedUpdateIDs, shown.topic.updateIDs != expectedUpdateIDs {
            return .init(
                state: "localOnly",
                topicID: topicID,
                updateID: shown.topic.updateIDs.last,
                reason: "Topic \(topicID) changed while preparing to publish (contains an unchecked update). Nothing left this machine.",
                syncState: .savedHere,
                pageReadable: "notVerified"
            )
        }
        let figureProblems = try service.figureProblems(of: shown.updates)
        if let first = figureProblems.first {
            return .init(
                state: "refused", topicID: topicID,
                reason: "A figure of this topic is not what SpinLab drew, so nothing was sent. \(first)", problems: figureProblems,
                syncState: .savedHere, pageReadable: "notVerified"
            )
        }
        let scriptURL = publishRootURL.appending(path: "scripts/publish_research_topics.py")
        guard fileManager.fileExists(atPath: scriptURL.path) else {
            return .init(state: "savedLocally", topicID: topicID, reason: "The publish helper is missing.", missing: "the publish helper script", syncState: .syncPending, pageReadable: "notVerified")
        }
        if let missing = WebLibraryPublishService().checkSystemTools() {
            return .init(state: "savedLocally", topicID: topicID, reason: missing, missing: missing, syncState: .syncPending, pageReadable: "notVerified")
        }

        let stage = fileManager.temporaryDirectory.appending(path: "spinlab-research-stage-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fileManager.removeItem(at: stage) }
        try stageHook?(.checked)
        try buildStage(at: stage, shown: shown)
        return try run(script: scriptURL, stage: stage, scope: scope, webRepo: webRepo, topicID: topicID, verifyOnly: verifyOnly)
    }

    // MARK: stage

    /// Everything comes from `shown`, the snapshot that was checked: `topic.json` (which may have grown on disk since), the
    /// updates it lists (whose folders never change once visible) and the index entry.
    private func buildStage(at stage: URL, shown: ResearchTopicShow) throws {
        let topicID = shown.topic.id
        let source = ResearchTopicStore(rootURL: service.rootURL, fileManager: fileManager).topicURL(topicID)
        let target = stage.appending(path: topicID, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: target.appending(path: "updates"), withIntermediateDirectories: true)
        let encoder = ResearchTopicStore.makeEncoder()
        try encoder.encode(shown.topic).write(to: target.appending(path: "topic.json"))
        for update in shown.topic.updateIDs {
            try fileManager.copyItem(at: source.appending(path: "updates/\(update)"), to: target.appending(path: "updates/\(update)"))
        }
        try stageHook?(.updatesCopied)
        try encoder.encode(Self.status(from: shown.datasets, checkedAt: ISO8601DateFormatter().string(from: now())))
            .write(to: target.appending(path: "status.json"))
        try encoder.encode(ResearchTopicSummary(topic: shown.topic, updates: shown.updates)).write(to: stage.appending(path: "index-entry.json"))
    }

    struct WebStatus: Codable, Equatable {
        struct Entry: Codable, Equatable {
            var usedRevisions: [Int]
            var currentRevision: Int?
            var state: String
        }
        var schema = "spinlab.research-status/v1"
        var checkedAt: String
        var datasets: [String: Entry]
    }

    /// `status.json` of the web copy: for each Dataset the revisions the updates used, the current one and the state.
    /// A Dataset revised after an update is `revised`; the update itself is not changed.
    static func status(from rows: [ResearchDatasetStatus], checkedAt: String) -> WebStatus {
        var entries: [String: WebStatus.Entry] = [:]
        for row in rows {
            var entry = entries[row.datasetID] ?? .init(usedRevisions: [], currentRevision: row.currentRevision, state: "current")
            if !entry.usedRevisions.contains(row.usedRevision) { entry.usedRevisions.append(row.usedRevision) }
            if row.state == "missing" { entry.state = "missing" } else if row.state == "revised", entry.state != "missing" { entry.state = "revised" }
            entries[row.datasetID] = entry
        }
        for key in entries.keys { entries[key]?.usedRevisions.sort() }
        return WebStatus(checkedAt: checkedAt, datasets: entries)
    }

    // MARK: helper

    /// The pickup credential is bound to one built-in origin, never a user-supplied hostname.
    static func accessInput(site: String, confirmed: Bool, store: PhoneAccessTokenProviding) throws -> Data? {
        let origin = URLSessionPendingSampleTransport.defaultSiteURL.absoluteString
        guard confirmed, site == origin || site == origin + "/", let token = store.token() else { return nil }
        return try JSONEncoder().encode(["site": origin, "id": token.clientId, "secret": token.clientSecret])
    }

    private func run(script: URL, stage: URL, scope: ResearchPublishScope, webRepo: URL, topicID: String, verifyOnly: String?) throws -> ResearchPublishResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "python3", script.path,
            "--web-repo", webRepo.path, "--remote", scope.remote, "--branch", scope.branch, "--site", scope.site,
            "--topic", topicID, "--stage", stage.path, "--work-dir", scopeStore.workDirectory.path,
            "--verify-seconds", String(verifySeconds), "--verify-interval", String(verifyInterval),
        ]
        if let verifyOnly { process.arguments?.append(contentsOf: ["--verify-only", verifyOnly]) }
        let access = try Self.accessInput(site: scope.site, confirmed: scope.isConfirmedByPerson && isolation == nil,
                                          store: KeychainPhoneAccessTokenStore())
        let input = Pipe()
        var env = ProcessInfo.processInfo.environment
        // The scripts lie inside the signed app: a cache file Python writes next to them breaks its signature.
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        if access != nil {
            process.arguments?.append("--access-stdin")
            process.standardInput = input
            for key in ["SSLKEYLOGFILE", "NODE_DEBUG", "NODE_OPTIONS", "PYTHONINSPECT"] { env.removeValue(forKey: key) }
        }
        process.environment = env
        try fileManager.createDirectory(at: scopeStore.workDirectory, withIntermediateDirectories: true)
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exitSemaphore.signal() }
        do { try process.run() } catch {
            return .init(
                state: "savedLocally", topicID: topicID,
                reason: "The publish helper could not start (\(Self.redactErrorText(error.localizedDescription, knownPaths: [service.rootURL.path, webRepo.path, scopeStore.workDirectory.path, stage.path]))). Run the command again.",
                syncState: .syncPending, pageReadable: "notVerified"
            )
        }

        if let access {
            defer { try? input.fileHandleForWriting.close() }
            try input.fileHandleForWriting.write(contentsOf: access)
        }

        let outBox = PipeDataBox()
        let errBox = PipeDataBox()
        let outDone = DispatchSemaphore(value: 0)
        let errDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            outBox.data = out.fileHandleForReading.readDataToEndOfFile()
            outDone.signal()
        }
        Thread.detachNewThread {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }

        let timedOut = exitSemaphore.wait(timeout: .now() + max(1, processTimeoutSeconds)) == .timedOut
        if timedOut {
            process.terminate()
            _ = exitSemaphore.wait(timeout: .now() + 5)
        }
        _ = outDone.wait(timeout: .now() + 10)
        _ = errDone.wait(timeout: .now() + 10)
        let outData = outBox.data
        let errData = errBox.data

        let knownPaths = [service.rootURL.path, webRepo.path, scopeStore.workDirectory.path, stage.path]
        let stderrSummary = access == nil ? Self.stderrSummary(from: errData, knownPaths: knownPaths) : nil

        if timedOut {
            let detail = stderrSummary.map { " (\($0))" } ?? ""
            return .init(
                state: "savedLocally", topicID: topicID,
                reason: "The publish helper did not finish within \(Int(max(1, processTimeoutSeconds.rounded()))) s\(detail). Nothing is lost; run the command again.",
                syncState: .syncPending, pageReadable: "notVerified"
            )
        }

        guard var result = try? JSONDecoder().decode(ResearchPublishResult.self, from: Data(outData.split(separator: UInt8(ascii: "\n")).last ?? [])) else {
            let detail = stderrSummary ?? "exit \(process.terminationStatus)"
            return .init(
                state: "savedLocally", topicID: topicID,
                reason: "The publish helper failed: \(detail). Nothing is lost; run the command again.",
                syncState: .syncPending, pageReadable: "notVerified"
            )
        }
        result.topicID = result.topicID ?? topicID
        if let reason = result.reason {
            result.reason = Self.redactErrorText(reason, knownPaths: knownPaths)
        }
        if result.state != "pageVerified", let stderrSummary, !stderrSummary.isEmpty {
            let existing = result.reason ?? ""
            if !existing.contains(stderrSummary) {
                result.reason = existing.isEmpty ? stderrSummary : "\(existing) (\(stderrSummary))"
            }
        }
        result.pageReadable = result.pageReadable ?? "notVerified"
        result.syncState = Self.syncState(for: result.state, pageReadable: result.pageReadable)
        return result
    }

    static func syncState(for publishState: String, pageReadable: String? = nil) -> ResearchSyncState {
        switch publishState {
        case "pageVerified":
            return pageReadable == "readable" ? .pageReadable : .onlineDataMatches
        case "pushed": return .pushed
        case "savedLocally": return .syncPending
        default: return .savedHere
        }
    }

    static func stderrSummary(from data: Data, knownPaths: [String] = []) -> String? {
        let raw = String(decoding: data, as: UTF8.self)
        let lines = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        let tail = lines.suffix(3).joined(separator: " | ")
        let redacted = redactErrorText(tail, knownPaths: knownPaths)
        return redacted.count > 300 ? String(redacted.prefix(297)) + "..." : redacted
    }

    static func redactErrorText(_ text: String, knownPaths: [String] = []) -> String {
        var out = text
        // Drop URL credentials (e.g. https://user:secret@host -> https://host).
        out = out.replacingOccurrences(of: "(?<=://)[^/@\\s]+@", with: "", options: .regularExpression)
        for path in knownPaths.sorted(by: { $0.count > $1.count }) where !path.isEmpty {
            out = out.replacingOccurrences(of: path, with: "<local-path>")
        }
        // Redact any remaining /Users/<name> private home paths.
        out = out.replacingOccurrences(of: "/Users/[^/\\s:\"']+", with: "~", options: .regularExpression)
        return out
    }
}

private final class PipeDataBox: @unchecked Sendable {
    var data = Data()
}
