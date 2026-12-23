import Foundation
import SpinLabCore

/// The background phone collector: the same binary as the app, run by a per-user launchd agent about once a
/// minute (`scripts/background_intake.sh` installs it with the app). Without opening a window it collects
/// what the phone page sent into the Library the app uses, then publishes the web library again, so the
/// phone sees its submission go from received, to in the Library, to on the page:
///
///     SpinLab --background-intake run       one collection, then exit
///     SpinLab --background-intake status    the last run's record
///
/// It writes only through `PhoneIntakeRun` and `WebLibraryPublishRun`, the entries the app window uses.
/// While the app has the Library open the app holds its write lease and collects as before; the collector
/// then does nothing. It holds the lease itself only while a run writes, and the app waits for that to end
/// (`LibraryWriteLease.backgroundHolderWait`). Submissions that need a person (held ones) wait for the app.
enum BackgroundPhoneIntake {
    static let flag = "--background-intake"

    /// nil when the launch is not this command, otherwise the process exit code.
    static func runIfRequested(arguments: [String]) -> Int32? {
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        let command = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        switch command {
        case "run":
            let environment = Environment()
            _ = environment.configureRules()
            let previous = environment.statusStore.load()
            let record = waitOnMainRunLoop { await run(environment: environment) }
            // Its log gets a line only when something happened or changed, not once a minute.
            if record.isNews(after: previous), let data = try? encoder.encode(record) { print(String(decoding: data, as: UTF8.self)) }
            return record.exitCode
        case "status":
            let record = Environment().statusStore.load()
            print(record.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? "{}")
            return 0
        default:
            fputs("Use \(flag) run or \(flag) status\n", stderr)
            return 2
        }
    }

    struct Environment {
        var configureRules: () -> String = LibraryMigrationRunner.configureRulesLikeTheApp
        var isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active
        var settingsStore = LibrarySettingsStore()
        var libraryStore = LibraryStore()
        var tokenProvider: any PhoneAccessTokenProviding = KeychainPhoneAccessTokenStore()
        var makeOpsTransport: (PhoneAccessToken) -> any PhoneOperationTransport = { URLSessionPhoneOperationTransport(token: $0) }
        var makeLegacyTransport: (PhoneAccessToken) -> any PendingSampleTransport = { URLSessionPendingSampleTransport(token: $0) }
        var choices: () -> NativeSampleSubstrateChoices = { NativeSampleSubstrateChoices.current() }
        var growthRules: () -> Result<GrowthRules, Error> = { GrowthRulesSource.current() }
        var lease: LibraryWriteLease = .shared
        var publisher: any WebLibraryPublishingCapability = WebLibraryPublishService()
        var publishRootURL: URL = PublishFeatureStore.defaultPublishRootURL
        var researchPublishDirectory: URL? = nil
        var statusStore = StatusStore()
        var logger: AppLogger = .shared
        var now: () -> Date = Date.init
        /// After a failed publish the next try waits this long, so a broken web repository is not rebuilt every minute.
        var publishRetryDelay: TimeInterval = 600
    }

    static func isRecentlyActive(
        statusStore: StatusStore = StatusStore(),
        isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active,
        now: () -> Date = Date.init
    ) -> Bool {
        guard isolation == nil else { return false }
        guard let record = statusStore.load() else { return false }
        return now().timeIntervalSince(record.ranAt) <= 180
    }

    /// What one run did, kept as the last-run record and printed.
    struct Record: Codable, Equatable {
        var schema = "spinlab.background-intake/v1"
        var ranAt: Date
        var version = AppVersion.current
        /// idle, collected, appOpen, noLibrary, noToken, isolated, failed
        var state: String
        var detail: String?
        var applied = 0
        var held = 0
        var problems: [String] = []
        /// The Library changed and the web page has not been published since.
        var publishOwed = false
        var lastAppliedAt: Date?
        var lastPublishAt: Date?
        /// pushed, noChanges, failed, waiting (another try after the retry delay), skipped (no Web Repository set)
        var lastPublishState: String?
        var lastPublishDetail: String?

        var exitCode: Int32 { state == "failed" || !problems.isEmpty || lastPublishState == "failed" ? 1 : 0 }

        func isNews(after previous: Record?) -> Bool {
            guard let previous else { return true }
            return applied > 0 || lastPublishAt != previous.lastPublishAt || state != previous.state
                || detail != previous.detail || problems != previous.problems
        }
    }

    static func run(environment env: Environment) async -> Record {
        let previous = env.statusStore.load()
        var record = Record(ranAt: env.now(), state: "idle")
        record.publishOwed = previous?.publishOwed ?? false
        record.lastAppliedAt = previous?.lastAppliedAt
        record.lastPublishAt = previous?.lastPublishAt
        record.lastPublishState = previous?.lastPublishState
        record.lastPublishDetail = previous?.lastPublishDetail
        defer { env.statusStore.save(record) }

        guard env.isolation == nil else {
            record.state = "isolated"
            record.detail = "Isolated test mode: production phone intake is disabled."
            return record
        }
        let settings = env.settingsStore.load()
        guard let rootPath = settings.rootPath, !rootPath.isEmpty else {
            record.state = "noLibrary"
            record.detail = "No Library is chosen in SpinLab."
            return record
        }
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        // The app window has the Library open: it collects and publishes itself.
        guard takeLease(env.lease, rootURL: rootURL) else {
            env.lease.release()
            record.state = "appOpen"
            return record
        }
        env.lease.release()

        if let token = env.tokenProvider.token() {
            let opsTransport = env.makeOpsTransport(token)
            let legacyTransport = env.makeLegacyTransport(token)
            do {
                if try await hasWaitingSubmissions(ops: opsTransport, legacy: legacyTransport) {
                    try await collect(rootURL: rootURL, settings: settings, ops: opsTransport, legacy: legacyTransport, env: env, record: &record)
                }
            } catch {
                env.lease.release()
                record.state = "failed"
                record.detail = error.localizedDescription
                env.logger.warning(.library, "Background phone collection failed", metadata: ["error": error.localizedDescription])
            }
            if record.publishOwed {
                await publish(settings: settings, rootURL: rootURL, env: env, record: &record)
            }
            recoverResearchTopics(settings: settings, rootURL: rootURL, env: env)
        } else {
            let recovered = recoverResearchTopics(settings: settings, rootURL: rootURL, env: env)
            if !recovered {
                record.state = "noToken"
                record.detail = "The phone pickup token is not set up in the Keychain, or could not be read this time."
            }
        }
        return record
    }

    @discardableResult
    private static func recoverResearchTopics(settings: LibrarySettings, rootURL: URL, env: Environment) -> Bool {
        let dir = env.researchPublishDirectory ?? ResearchPublishScopeStore.defaultDirectory(isolation: env.isolation)
        let scopeStore = ResearchPublishScopeStore(directory: dir)
        let syncStore = ResearchTopicSyncStore(directory: dir)
        let service = ResearchTopicService(rootURL: rootURL, assets: LibraryAssetService(libraryStore: env.libraryStore), lease: env.lease)
        let webRepo = settings.webLibraryRepoPath.flatMap { raw -> URL? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed, isDirectory: true)
        }
        let publisher = ResearchTopicPublisher(
            service: service, scopeStore: scopeStore, webRepo: webRepo,
            publishRootURL: env.publishRootURL, isolation: env.isolation
        )
        do {
            let results = try ResearchTopicSyncCoordinator.recoverPending(
                libraryRoot: rootURL, service: service, scopeStore: scopeStore, syncStore: syncStore, publisher: publisher, now: env.now
            )
            return !results.isEmpty
        } catch {
            env.logger.warning(.library, "Background research topic sync recovery failed", metadata: [
                "error": error.localizedDescription
            ])
            return false
        }
    }

    private static func takeLease(_ lease: LibraryWriteLease, rootURL: URL) -> Bool {
        LibraryMigrationGuard.acquire(lease, rootURL: rootURL, as: .background) == .writable
    }

    /// Only submissions the collector can apply count; held ones wait for a person in the app.
    static func hasWaitingSubmissions(ops: any PhoneOperationTransport, legacy: any PendingSampleTransport) async throws -> Bool {
        do {
            let waiting = try await ops.fetchOperations(statuses: ["accepted"])
            if !waiting.isEmpty { return true }
        } catch PhonePickupTransportError.unexpectedResponse(let message) where message == "status 404" {
            // A server without /api/desktop/ops: only the legacy queue exists.
        }
        let legacyWaiting = try await legacy.fetchPending()
        return !legacyWaiting.isEmpty
    }

    private static func collect(
        rootURL: URL, settings: LibrarySettings, ops: any PhoneOperationTransport, legacy: any PendingSampleTransport,
        env: Environment, record: inout Record
    ) async throws {
        guard takeLease(env.lease, rootURL: rootURL) else {
            env.lease.release()
            record.state = "appOpen"
            return
        }
        defer { env.lease.release() }
        let choices = env.choices()
        let intake = PhoneIntakeRun(
            rootURL: rootURL, libraryStore: env.libraryStore, settings: settings, choices: choices,
            growthApplier: PhoneIntakeRun.growthApplier(rootPath: rootURL.path, store: env.libraryStore, settings: settings,
                                                        choices: choices, rules: env.growthRules()),
            opsTransport: ops, legacyTransport: legacy, lease: env.lease
        )
        let outcome = try await intake.run()
        let summary = outcome.summary
        record.state = "collected"
        record.applied = summary.applied
        record.held = summary.held.count
        record.problems = summary.rejected + summary.failed
            + (summary.markFailures > 0 ? ["\(summary.markFailures) could not be marked received"] : [])
        if let reason = outcome.stopReason { record.problems.append(reason) }
        if summary.needsLibraryPublish {
            record.publishOwed = true
            record.lastAppliedAt = env.now()
            record.lastPublishState = nil
            record.lastPublishDetail = nil
        }
        env.logger.info(.library, "Background phone collection", metadata: [
            "applied": String(summary.applied), "held": String(summary.held.count), "problems": String(record.problems.count)
        ])
        for problem in record.problems {
            env.logger.warning(.library, "Background phone collection left a submission waiting", metadata: ["reason": problem])
        }
    }

    private static func publish(settings: LibrarySettings, rootURL: URL, env: Environment, record: inout Record) async {
        if record.lastPublishState == "failed" || record.lastPublishState == "waiting",
           let last = record.lastPublishAt, env.now().timeIntervalSince(last) < env.publishRetryDelay {
            record.lastPublishState = "waiting"
            return
        }
        guard let webPath = settings.webLibraryRepoPath?.trimmingCharacters(in: .whitespacesAndNewlines), !webPath.isEmpty else {
            record.lastPublishState = "skipped"
            record.lastPublishDetail = PublishFeatureStore.noWebRepoSelectedMessage
            return
        }
        let webRepoURL = URL(fileURLWithPath: webPath, isDirectory: true)
        guard FileManager.default.fileExists(atPath: webRepoURL.appending(path: ".git").path) else {
            record.lastPublishAt = env.now()
            record.lastPublishState = "failed"
            record.lastPublishDetail = PublishFeatureStore.webRepoNotGitMessage(webPath)
            return
        }
        let lines = LineCollector()
        let outcome: PublishOutcome
        do {
            let exitCode = try await WebLibraryPublishRun.run(
                publisher: env.publisher, publishRootURL: env.publishRootURL, libraryRootURL: rootURL, webRepoURL: webRepoURL
            ) { kind, line in lines.append(.init(kind: kind, line: line)) }
            outcome = PublishOutcomeResolver.resolve(exitCode: exitCode, outputLines: lines.all)
        } catch {
            outcome = .failed(stage: .launch, summary: error.localizedDescription)
        }
        record.lastPublishAt = env.now()
        switch outcome {
        case .pushedToRemote:
            record.publishOwed = false
            record.lastPublishState = "pushed"
            record.lastPublishDetail = nil
        case .noChanges:
            record.publishOwed = false
            record.lastPublishState = "noChanges"
            record.lastPublishDetail = nil
        case let .failed(stage, summary):
            record.lastPublishState = "failed"
            record.lastPublishDetail = "\(stage.rawValue): \(summary)"
            env.logger.warning(.library, "Background web library publish failed", metadata: ["stage": stage.rawValue, "reason": summary])
        case .idle, .running:
            break
        }
    }

    /// The last-run record, beside the app's other internal state.
    struct StatusStore {
        var url: URL = AppInternalPaths().appSupportDirectoryURL.appending(path: "background_intake.json")

        func load() -> Record? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode(Record.self, from: data)
        }

        func save(_ record: Record) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(record) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                // failure-handled: the record is only a status note; the run itself already finished
                AppLogger.shared.warning(.library, "Background phone collection record not saved", metadata: ["error": error.localizedDescription])
            }
        }
    }

    private final class LineCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [PublishOutputLine] = []
        func append(_ line: PublishOutputLine) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [PublishOutputLine] { lock.lock(); defer { lock.unlock() }; return lines }
    }

    /// Runs async work to the end while the main run loop turns: the command runs from the app's launch,
    /// before the app's own run loop has started.
    static func waitOnMainRunLoop<Value>(_ work: @escaping () async -> Value) -> Value {
        let box = ResultBox<Value>()
        Task.detached { box.set(await work()) }
        while box.get() == nil { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
        return box.get()!
    }

    private final class ResultBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value?
        func set(_ newValue: Value) { lock.lock(); value = newValue; lock.unlock() }
        func get() -> Value? { lock.lock(); defer { lock.unlock() }; return value }
    }
}
