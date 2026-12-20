import CryptoKit
import Foundation
import Observation
import SpinLabCore

/// What started a web library publish.
enum PublishTrigger: String, Sendable, Equatable {
    case manual
    case automatic
}

/// The step of the publish script that failed.
enum PublishFailureStage: String, Sendable, Equatable {
    case export
    case validate
    case check
    case publish
    case process
    case launch
}

enum PublishOutcome: Equatable {
    case idle
    case running
    case noChanges
    /// Changes were committed and pushed to the web repository. Whether Cloudflare finished deploying is not known.
    case pushedToRemote
    case failed(stage: PublishFailureStage, summary: String)
}

struct PublishOutputLine: Sendable, Hashable {
    var kind: WebLibraryPublishOutputKind
    var line: String
}

/// Pure interpretation of a finished publish script run.
enum PublishOutcomeResolver {
    static let noChangesMarker = "No web snapshot changes"

    static func resolve(exitCode: Int32, outputLines: [PublishOutputLine]) -> PublishOutcome {
        if exitCode == 0 {
            let hasNoChanges = outputLines.contains { $0.line.contains(noChangesMarker) }
            return hasNoChanges ? .noChanges : .pushedToRemote
        }
        return .failed(stage: failureStage(outputLines: outputLines), summary: failureSummary(exitCode: exitCode, outputLines: outputLines))
    }

    static func failureStage(outputLines: [PublishOutputLine]) -> PublishFailureStage {
        for entry in outputLines.reversed() {
            let line = entry.line
            guard line.hasPrefix("[publish-web] ") else { continue }
            if line.contains("Exporting") { return .export }
            if line.contains("Validating") { return .validate }
            if line.contains("Checking") { return .check }
            if line.contains("Publishing") { return .publish }
        }
        return .process
    }

    static func failureSummary(exitCode: Int32, outputLines: [PublishOutputLine]) -> String {
        if let stderrLine = outputLines.reversed().first(where: { $0.kind == .stderr })?.line.trimmingCharacters(in: .whitespacesAndNewlines),
           !stderrLine.isEmpty {
            return stderrLine
        }
        if let lastLine = outputLines.last?.line.trimmingCharacters(in: .whitespacesAndNewlines), !lastLine.isEmpty {
            return lastLine
        }
        return "Publish script exited with code \(exitCode)."
    }
}

/// The single owner of web library publishing: its status (memory only) and the one orchestration entry.
/// Manual and automatic publishes both go through `publishWebLibrary(trigger:)`. Both the Library to publish
/// (`selectedLibraryRootPath`) and the target Web Repository (`selectedWebRepoPath`) come solely from SpinLab
/// settings; scripts and templates come from the app's bundled `Publish/` directory.
@MainActor
@Observable
final class PublishFeatureStore {
    nonisolated static let siteURLString = "https://spinlab-web-library.pages.dev"
    nonisolated static let noLibrarySelectedMessage = "No Library is selected. Choose a Library in the Library area first."
    nonisolated static let noWebRepoSelectedMessage = "No Web Repository is selected. Choose a Web Repository folder on this page first."
    nonisolated static let deploymentUnverifiedMessage = "Pushed to GitHub. Cloudflare deployment not verified."

    nonisolated static func libraryNotFoundMessage(_ path: String) -> String {
        "Selected Library folder does not exist on disk: \(path). Choose a valid Library in the Library area."
    }

    nonisolated static func webRepoNotFoundMessage(_ path: String) -> String {
        "Selected Web Repository folder does not exist on disk: \(path). Choose an existing SpinLab-Web-Library clone."
    }

    nonisolated static func webRepoNotGitMessage(_ path: String) -> String {
        "Selected Web Repository is not a Git repository (missing .git): \(path). Choose a Git clone of SpinLab-Web-Library."
    }

    /// Resolves the bundled Publish runtime directory (`Contents/Resources/Publish` in a packaged `.app`),
    /// falling back to the current working directory only during non-packaged CLI test runs (`swift test`).
    nonisolated static var defaultPublishRootURL: URL {
        if let bundled = Bundle.main.resourceURL?.appending(path: "Publish"),
           FileManager.default.fileExists(atPath: bundled.appending(path: "scripts/publish_web_library.sh").path) {
            return bundled
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    }

    /// Computes a short SHA-1 fingerprint across the bundled scripts and web template files.
    nonisolated static func computeBundleFingerprint(at publishRootURL: URL) -> String {
        let fm = FileManager.default
        let templateDir: URL = {
            let bundled = publishRootURL.appending(path: "WebLibraryTemplate")
            if fm.fileExists(atPath: bundled.path) { return bundled }
            return publishRootURL.appending(path: "Resources/WebLibraryTemplate")
        }()
        let scriptsDir = publishRootURL.appending(path: "scripts")
        var candidateURLs: [URL] = []

        if let templateItems = try? fm.contentsOfDirectory(at: templateDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            candidateURLs.append(contentsOf: templateItems.sorted { $0.lastPathComponent < $1.lastPathComponent })
        }
        for scriptName in [
            "publish_web_library.sh",
            "export_static_library.py",
            "validate_web_library.py",
            "check_web_library_page.py",
            "check_web_library_changes.py",
            "publish_research_topics.py",
        ] {
            let url = scriptsDir.appending(path: scriptName)
            if fm.fileExists(atPath: url.path) {
                candidateURLs.append(url)
            }
        }

        var hasher = Insecure.SHA1()
        var hashedCount = 0
        for fileURL in candidateURLs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue,
                  let data = try? Data(contentsOf: fileURL) else {
                continue
            }
            hasher.update(data: data)
            hashedCount += 1
        }
        guard hashedCount > 0 else { return "unavailable" }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(10))
    }

    private(set) var outcome: PublishOutcome = .idle
    private(set) var trigger: PublishTrigger?
    /// The Library this run publishes (SpinLab's selected Library); nil when none was selected.
    private(set) var libraryRootPath: String?
    /// The Web Repository this run targets (SpinLab's configured Web Repository); nil when none was selected.
    private(set) var webRepoPath: String?
    private(set) var outputLines: [PublishOutputLine] = []
    private(set) var completedAt: Date?

    // Research topic authorization & sync state (read from the existing stores; no second status store).
    private(set) var researchSnapshot = PublishResearchSnapshot()
    private(set) var activeResearchTopicID: String?
    private(set) var researchActionMessage: String?
    private(set) var researchActionIsError = false
    private(set) var researchTopicsExpanded = true

    /// Set only by the real app window: automatic publishing never runs from tests or previews.
    var autoPublishEnabled = false
    /// SpinLab's currently selected Library path (the only source of truth for what is published).
    @ObservationIgnored var selectedLibraryRootPath: () -> String? = { nil }
    /// SpinLab's currently configured Web Repository path (`LibrarySettings.webLibraryRepoPath`).
    @ObservationIgnored var selectedWebRepoPath: () -> String? = { nil }
    @ObservationIgnored var researchPublishDirectory: URL? = nil

    @ObservationIgnored private let publisher: any WebLibraryPublishingCapability
    @ObservationIgnored let publishRootURL: URL
    @ObservationIgnored let bundleFingerprint: String
    /// When true (the default in production), `publishWebLibrary` verifies that `libraryRootPath` and
    /// `webRepoPath/.git` exist on disk before invoking `publisher`. Tests that pass synthetic path strings
    /// with a mock `publisher` may set this to `false` or create real temporary directories.
    @ObservationIgnored var validatePathsOnDisk: Bool
    @ObservationIgnored private lazy var autoPublisher = WebLibraryAutoPublisher(
        isPublishing: { [weak self] in self?.isRunning ?? false },
        startPublish: { [weak self] in self?.publishWebLibrary(trigger: .automatic) }
    )

    init(
        publisher: any WebLibraryPublishingCapability = WebLibraryPublishService(),
        publishRootURL: URL = PublishFeatureStore.defaultPublishRootURL,
        validatePathsOnDisk: Bool = true
    ) {
        self.publisher = publisher
        self.publishRootURL = publishRootURL
        self.bundleFingerprint = Self.computeBundleFingerprint(at: publishRootURL)
        self.validatePathsOnDisk = validatePathsOnDisk
    }

    var isRunning: Bool { outcome == .running }

    /// True when a whole-Library auto-publish has been queued (including while waiting for the debounce timer).
    var hasPendingWholeLibraryAutoPublish: Bool { autoPublisher.hasPendingPublish }

    var effectiveResearchPublishDirectory: URL {
        researchPublishDirectory ?? ResearchPublishScopeStore.defaultDirectory(isolation: IsolatedLaunch.active)
    }

    var researchScope: ResearchPublishScope? { researchSnapshot.scope }
    var pendingScopeRequest: ResearchPublishScopeRequest? { researchSnapshot.pendingRequest }
    var researchTopicRows: [PublishResearchTopicRow] { researchSnapshot.rows }

    var scriptTemplateVersionDisplay: String {
        "\(AppVersion.current) (\(bundleFingerprint))"
    }

    /// Returns a human-readable reason if Library or Web Repository settings are missing or invalid, or `nil` when ready.
    func preflightIssue(libraryPath: String?, webRepoPath: String?) -> String? {
        let fm = FileManager.default
        let trimmedLibrary = libraryPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedLibrary.isEmpty else {
            return Self.noLibrarySelectedMessage
        }
        if validatePathsOnDisk {
            var isLibDir: ObjCBool = false
            if !fm.fileExists(atPath: trimmedLibrary, isDirectory: &isLibDir) || !isLibDir.boolValue {
                return Self.libraryNotFoundMessage(trimmedLibrary)
            }
        }

        let trimmedWebRepo = webRepoPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedWebRepo.isEmpty else {
            return Self.noWebRepoSelectedMessage
        }
        if validatePathsOnDisk {
            var isWebDir: ObjCBool = false
            if !fm.fileExists(atPath: trimmedWebRepo, isDirectory: &isWebDir) || !isWebDir.boolValue {
                return Self.webRepoNotFoundMessage(trimmedWebRepo)
            }
            let gitPath = URL(fileURLWithPath: trimmedWebRepo).appending(path: ".git").path
            if !fm.fileExists(atPath: gitPath) {
                return Self.webRepoNotGitMessage(trimmedWebRepo)
            }
        }
        return nil
    }

    // MARK: Triggers

    /// Only the lists the phone page shows (labs, growth materials, substrates) matter to it.
    nonisolated static func shouldAutoPublishAfterRulesSave(section: RulesPanelSection, autoPublishEnabled: Bool) -> Bool {
        autoPublishEnabled && (section == .sampleIdentification || section == .libraryRegistry)
    }

    /// A Rules Book section was saved: publish again shortly if it changes what the phone page shows.
    func rulesSectionSaved(_ section: RulesPanelSection) {
        guard Self.shouldAutoPublishAfterRulesSave(section: section, autoPublishEnabled: autoPublishEnabled) else { return }
        autoPublisher.requestPublish()
    }

    /// The Library changed (launch load, new / edited / imported / collected samples). Repeated changes
    /// become one publish, and a publish with nothing new is a no-op.
    func libraryChanged() {
        recoverPendingResearchSyncs()
        guard autoPublishEnabled else { return }
        autoPublisher.requestPublish()
    }

    // MARK: Research topic sync (#710)

    /// Returns `true` when a research draft must be kept local at save time (`localOnly == true` or
    /// no matching publish authorization), so `ResearchTopicService.save` records `localOnly: true` atomically.
    nonisolated static func shouldKeepResearchSaveLocal(
        draft: ResearchDraft,
        libraryRoot: URL,
        webRepoPath: String?,
        isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active,
        directory: URL? = nil
    ) -> Bool {
        if draft.localOnly == true { return true }
        let dir = directory ?? ResearchPublishScopeStore.defaultDirectory(isolation: isolation)
        let scopeStore = ResearchPublishScopeStore(directory: dir)
        let trimmedRepo = webRepoPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let webRepo = (trimmedRepo?.isEmpty == false) ? trimmedRepo.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
        return ResearchTopicSyncCoordinator.authorizationIssue(
            topicID: draft.topic.id ?? "",
            libraryRoot: libraryRoot,
            scopeStore: scopeStore,
            webRepo: webRepo,
            isolation: isolation
        ) != nil
    }

    struct ResearchSyncSaveOutcome: Sendable {
        let record: ResearchTopicSyncRecord?
        let syncState: ResearchSyncState
        let syncNote: String?
        let syncHoldReason: ResearchSyncHoldReason?
    }

    /// Called synchronously right after `ResearchTopicSaveQueue` saves an update inside the open app,
    /// before the response file is written, so `sync-state.json` is up to date when the caller wakes.
    nonisolated static func recordResearchSaveForSync(
        result: ResearchSaveResult,
        draft: ResearchDraft,
        libraryRoot: URL,
        webRepoPath: String?,
        isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active,
        directory: URL? = nil
    ) -> ResearchSyncSaveOutcome {
        let dir = directory ?? ResearchPublishScopeStore.defaultDirectory(isolation: isolation)
        let scopeStore = ResearchPublishScopeStore(directory: dir)
        let syncStore = ResearchTopicSyncStore(directory: dir)
        let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()))
        let trimmedRepo = webRepoPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let webRepo = (trimmedRepo?.isEmpty == false) ? trimmedRepo.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
        var updated = result
        let record = ResearchSyncDecision.recordAfterSave(
            into: &updated,
            draft: draft,
            service: service,
            scopeStore: scopeStore,
            syncStore: syncStore,
            webRepo: webRepo,
            isolation: isolation,
            backgroundActive: true
        )
        let state = updated.syncState.flatMap(ResearchSyncState.init(rawValue:)) ?? .savedHere
        let holdReason = updated.syncHoldReason.flatMap(ResearchSyncHoldReason.init(rawValue:))
        return ResearchSyncSaveOutcome(record: record, syncState: state, syncNote: updated.syncNote, syncHoldReason: holdReason)
    }

    /// Starts syncing one research topic in the background without touching whole-Library export.
    @discardableResult
    func syncResearchTopic(topicID: String, libraryRoot: URL) -> Task<Void, Never> {
        let publishRootURL = self.publishRootURL
        let rawWebRepo = selectedWebRepoPath()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let webRepo = (rawWebRepo?.isEmpty == false) ? rawWebRepo.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
        let isolation = IsolatedLaunch.active
        let dir = effectiveResearchPublishDirectory
        return Task.detached(priority: .utility) { [weak self] in
            let scopeStore = ResearchPublishScopeStore(directory: dir)
            let syncStore = ResearchTopicSyncStore(directory: dir)
            let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()))
            let publisher = ResearchTopicPublisher(
                service: service,
                scopeStore: scopeStore,
                webRepo: webRepo,
                publishRootURL: publishRootURL,
                isolation: isolation
            )
            _ = try? ResearchTopicSyncCoordinator.publishTopic(
                topicID: topicID,
                service: service,
                scopeStore: scopeStore,
                syncStore: syncStore,
                publisher: publisher
            )
            await MainActor.run { [weak self] in
                self?.refreshResearchStatus()
            }
        }
    }

    // MARK: Research authorization & actions (Publish page)

    func setResearchTopicsExpanded(_ expanded: Bool) {
        researchTopicsExpanded = expanded
    }

    func refreshResearchStatus() {
        researchSnapshot = PublishResearchSnapshot.load(
            libraryRootPath: selectedLibraryRootPath(),
            publishDirectory: effectiveResearchPublishDirectory
        )
    }

    private func openLibraryID() -> String? {
        guard let rawLibrary = selectedLibraryRootPath()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawLibrary.isEmpty else { return nil }
        return try? LibraryIdentityService.readLibraryId(rootURL: URL(fileURLWithPath: rawLibrary, isDirectory: true))
    }

    /// Called only from the Publish page's confirmation sheet (a person's action).
    /// Confirms only if `expected` still matches the stored waiting request and belongs to the open Library.
    func confirmPendingScopeRequest(matching expected: ResearchPublishScopeRequest) {
        guard let currentID = openLibraryID(), !currentID.isEmpty, expected.libraryID == currentID else {
            researchActionMessage = "This authorization request is for a different Library than the one currently open. Nothing was authorized."
            researchActionIsError = true
            refreshResearchStatus()
            return
        }
        let store = ResearchPublishScopeStore(directory: effectiveResearchPublishDirectory)
        do {
            _ = try store.confirmPendingRequest(matching: expected)
            researchActionMessage = "Authorization confirmed. AI drafts inside this scope will now sync automatically after saving."
            researchActionIsError = false
            refreshResearchStatus()
        } catch {
            researchActionMessage = "Could not confirm the request: \(error.localizedDescription)"
            researchActionIsError = true
            refreshResearchStatus()
        }
    }

    /// Dismisses a waiting authorization request without authorizing anything.
    func dismissPendingScopeRequest() {
        let store = ResearchPublishScopeStore(directory: effectiveResearchPublishDirectory)
        do {
            _ = try store.clearPendingRequest()
            researchActionMessage = "Waiting request dismissed. Nothing was authorized."
            researchActionIsError = false
            refreshResearchStatus()
        } catch {
            researchActionMessage = "Could not dismiss the request: \(error.localizedDescription)"
            researchActionIsError = true
            refreshResearchStatus()
        }
    }

    /// Revokes the active authorization and clears any waiting request. Already published content stays online.
    func revokeResearchAuthorization() {
        let store = ResearchPublishScopeStore(directory: effectiveResearchPublishDirectory)
        do {
            let cleared = try store.clear()
            let clearedPending = try store.clearPendingRequest()
            if cleared || clearedPending {
                researchActionMessage = "Authorization revoked. Further sending has stopped. Already published content stays online."
            } else {
                researchActionMessage = "No authorization was active."
            }
            researchActionIsError = false
            refreshResearchStatus()
        } catch {
            researchActionMessage = "Could not revoke the authorization: \(error.localizedDescription)"
            researchActionIsError = true
            refreshResearchStatus()
        }
    }

    /// Retries syncing one topic, always re-checking the current authorization first.
    @discardableResult
    func retryResearchTopic(topicID: String) -> Task<Void, Never>? {
        guard activeResearchTopicID == nil else { return nil }
        guard let rawLibrary = selectedLibraryRootPath()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawLibrary.isEmpty else {
            researchActionMessage = Self.noLibrarySelectedMessage
            researchActionIsError = true
            return nil
        }
        let libraryRoot = URL(fileURLWithPath: rawLibrary, isDirectory: true)
        let rawWebRepo = selectedWebRepoPath()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let webRepo = (rawWebRepo?.isEmpty == false) ? rawWebRepo.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
        let dir = effectiveResearchPublishDirectory
        let publishRootURL = self.publishRootURL
        let isolation = IsolatedLaunch.active
        activeResearchTopicID = topicID
        researchActionMessage = nil
        researchActionIsError = false
        return Task.detached(priority: .utility) { [weak self] in
            let scopeStore = ResearchPublishScopeStore(directory: dir)
            let syncStore = ResearchTopicSyncStore(directory: dir)
            let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()))
            let publisher = ResearchTopicPublisher(
                service: service,
                scopeStore: scopeStore,
                webRepo: webRepo,
                publishRootURL: publishRootURL,
                isolation: isolation
            )
            let resultMessage: (String, Bool)
            do {
                let res = try ResearchTopicSyncCoordinator.retryFromPublishPage(
                    topicID: topicID,
                    service: service,
                    scopeStore: scopeStore,
                    syncStore: syncStore,
                    publisher: publisher
                )
                if res.state == "pageVerified" {
                    let readability = PublishResearchPresentation.pageReadableText(
                        for: res.pageReadable ?? "notVerified",
                        verified: res.pageReadable == "readable"
                    )
                    resultMessage = ("Online data matches for this topic. \(readability)", false)
                } else {
                    resultMessage = (
                        res.reason ?? "Sync state: \(PublishResearchPresentation.stateLabel(for: res.syncState ?? .syncPending)).",
                        res.state == "refused" || res.state == "localOnly"
                    )
                }
            } catch {
                resultMessage = ("Retry failed: \(error.localizedDescription)", true)
            }
            await MainActor.run { [weak self] in
                self?.activeResearchTopicID = nil
                self?.researchActionMessage = resultMessage.0
                self?.researchActionIsError = resultMessage.1
                self?.refreshResearchStatus()
            }
        }
    }

    /// Releases held-back or unrecorded updates for one topic after a person confirms in the Publish page,
    /// then syncs under the current authorization. Never called by an agent command.
    @discardableResult
    func releaseHeldUpdates(topicID: String, updateIDs: [String]) -> Task<Void, Never>? {
        guard activeResearchTopicID == nil else { return nil }
        guard !updateIDs.isEmpty else {
            researchActionMessage = "No updates were selected to release. Nothing was released."
            researchActionIsError = true
            return nil
        }
        guard let rawLibrary = selectedLibraryRootPath()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawLibrary.isEmpty else {
            researchActionMessage = Self.noLibrarySelectedMessage
            researchActionIsError = true
            return nil
        }
        let libraryRoot = URL(fileURLWithPath: rawLibrary, isDirectory: true)
        let rawWebRepo = selectedWebRepoPath()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let webRepo = (rawWebRepo?.isEmpty == false) ? rawWebRepo.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
        let dir = effectiveResearchPublishDirectory
        let publishRootURL = self.publishRootURL
        let isolation = IsolatedLaunch.active
        activeResearchTopicID = topicID
        researchActionMessage = nil
        researchActionIsError = false
        return Task.detached(priority: .utility) { [weak self] in
            let scopeStore = ResearchPublishScopeStore(directory: dir)
            let syncStore = ResearchTopicSyncStore(directory: dir)
            let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()))
            let publisher = ResearchTopicPublisher(
                service: service,
                scopeStore: scopeStore,
                webRepo: webRepo,
                publishRootURL: publishRootURL,
                isolation: isolation
            )
            let resultMessage: (String, Bool)
            do {
                let res = try ResearchTopicSyncCoordinator.releaseHeldUpdates(
                    topicID: topicID,
                    updateIDs: updateIDs,
                    service: service,
                    scopeStore: scopeStore,
                    syncStore: syncStore,
                    publisher: publisher
                )
                if res.state == "pageVerified" {
                    let readability = PublishResearchPresentation.pageReadableText(
                        for: res.pageReadable ?? "notVerified",
                        verified: res.pageReadable == "readable"
                    )
                    resultMessage = ("Released and synced. Online data matches. \(readability)", false)
                } else {
                    resultMessage = (res.reason ?? "Release state: \(PublishResearchPresentation.stateLabel(for: res.syncState ?? .syncPending)).", res.state == "refused" || res.state == "localOnly")
                }
            } catch {
                resultMessage = ("Could not release update: \(error.localizedDescription)", true)
            }
            await MainActor.run { [weak self] in
                self?.activeResearchTopicID = nil
                self?.researchActionMessage = resultMessage.0
                self?.researchActionIsError = resultMessage.1
                self?.refreshResearchStatus()
            }
        }
    }

    /// Recovers any unfinished research topic syncs (`syncPending` / `pushed`) for the selected Library.
    @discardableResult
    func recoverPendingResearchSyncs() -> Task<Void, Never>? {
        guard let rawLibrary = selectedLibraryRootPath()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawLibrary.isEmpty else { return nil }
        let libraryRoot = URL(fileURLWithPath: rawLibrary, isDirectory: true)
        let publishRootURL = self.publishRootURL
        let rawWebRepo = selectedWebRepoPath()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let webRepo = (rawWebRepo?.isEmpty == false) ? rawWebRepo.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
        let isolation = IsolatedLaunch.active
        return Task.detached(priority: .utility) { [researchPublishDirectory] in
            let dir = researchPublishDirectory ?? ResearchPublishScopeStore.defaultDirectory(isolation: isolation)
            let scopeStore = ResearchPublishScopeStore(directory: dir)
            let syncStore = ResearchTopicSyncStore(directory: dir)
            let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()))
            let publisher = ResearchTopicPublisher(
                service: service,
                scopeStore: scopeStore,
                webRepo: webRepo,
                publishRootURL: publishRootURL,
                isolation: isolation
            )
            do {
                _ = try ResearchTopicSyncCoordinator.recoverPending(
                    libraryRoot: libraryRoot,
                    service: service,
                    scopeStore: scopeStore,
                    syncStore: syncStore,
                    publisher: publisher
                )
            } catch {
                AppLogger.shared.warning(.library, "Pending research topic sync recovery failed", metadata: [
                    "error": error.localizedDescription
                ])
            }
        }
    }

    // MARK: Orchestration (the one entry)

    func publishWebLibrary(trigger: PublishTrigger = .manual) {
        guard !isRunning else { return }
        let rawLibraryPath = selectedLibraryRootPath()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawWebRepoPath = selectedWebRepoPath()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveLibraryPath = (rawLibraryPath?.isEmpty == false) ? rawLibraryPath : nil
        let effectiveWebRepoPath = (rawWebRepoPath?.isEmpty == false) ? rawWebRepoPath : nil

        // When no Web Repository has been configured yet, automatic background triggers (Library load,
        // sample edits, Rules saves) are a quiet no-op so they do not record a spurious launch failure or
        // wipe the last real publish status; the Settings card already shows the inline guidance, and
        // manual clicks still fail explicitly with the reason.
        if trigger == .automatic, effectiveWebRepoPath == nil {
            autoPublisher.publishFinished()
            return
        }

        if let issue = preflightIssue(libraryPath: effectiveLibraryPath, webRepoPath: effectiveWebRepoPath) {
            begin(trigger: trigger, libraryRootPath: effectiveLibraryPath, webRepoPath: effectiveWebRepoPath)
            fail(launchSummary: issue)
            autoPublisher.publishFinished()
            return
        }

        guard let rootPath = effectiveLibraryPath, let webPath = effectiveWebRepoPath else { return }
        let libraryRootURL = URL(fileURLWithPath: rootPath)
        let webRepoURL = URL(fileURLWithPath: webPath)
        let publishRootURL = self.publishRootURL
        let publisher = self.publisher

        begin(trigger: trigger, libraryRootPath: rootPath, webRepoPath: webPath)

        // Output lines go through one ordered stream and are all appended before the outcome is decided,
        // so the result never reads incomplete output and late lines cannot reach the next run.
        let (lines, continuation) = AsyncStream.makeStream(of: PublishOutputLine.self)
        let consumer = Task { @MainActor [weak self] in
            for await entry in lines {
                self?.appendOutput(kind: entry.kind, line: entry.line)
            }
        }

        Task.detached(priority: .utility) { [weak self] in
            guard let self else {
                continuation.finish()
                return
            }
            do {
                let exitCode = try await WebLibraryPublishRun.run(
                    publisher: publisher,
                    publishRootURL: publishRootURL,
                    libraryRootURL: libraryRootURL,
                    webRepoURL: webRepoURL
                ) { kind, line in
                    continuation.yield(PublishOutputLine(kind: kind, line: line))
                }
                continuation.finish()
                await consumer.value
                await MainActor.run {
                    self.finish(exitCode: exitCode)
                    self.autoPublisher.publishFinished()
                }
            } catch {
                continuation.finish()
                await consumer.value
                let appError = AppError.from(error, fallback: "Failed to publish web library.")
                await MainActor.run {
                    self.fail(launchSummary: appError.localizedDescription)
                    self.autoPublisher.publishFinished()
                }
            }
        }
    }

    // MARK: State transitions

    func begin(trigger: PublishTrigger, libraryRootPath: String?, webRepoPath: String? = nil) {
        outcome = .running
        self.trigger = trigger
        self.libraryRootPath = libraryRootPath
        self.webRepoPath = webRepoPath
        outputLines = []
        completedAt = nil
    }

    func appendOutput(kind: WebLibraryPublishOutputKind, line: String) {
        outputLines.append(.init(kind: kind, line: line))
    }

    func finish(exitCode: Int32, now: Date = Date()) {
        outcome = PublishOutcomeResolver.resolve(exitCode: exitCode, outputLines: outputLines)
        completedAt = now
    }

    func fail(launchSummary: String, now: Date = Date()) {
        outcome = .failed(stage: .launch, summary: launchSummary)
        completedAt = now
    }
}
