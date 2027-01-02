import Foundation
import SpinLabCore

/// What `topics submit` prints (#666 part G): one answer for the whole request, from figures to the page.
struct ResearchSubmitResult: Codable, Equatable {
    struct Figures: Codable, Equatable {
        var state: String
        var images = 0
        var imageBytes = 0
        var dataBytes = 0
        var seconds = 0.0
    }
    struct Inputs: Codable, Equatable {
        var selected = 0
        var analyzed = 0
        var excluded = 0
        var failed = 0
        /// Every input that was not analysed, with the reason.
        var notAnalyzed: [ResearchInputItem] = []
    }
    struct Row: Codable, Equatable {
        var sample: String
        var sampleUID: String
        var temperatureK: Double?
        var harmonic: Int?
        var device: String?
        var state: String
        var reason: String?
    }
    struct Coverage: Codable, Equatable {
        var total = 0
        var byState: [String: Int] = [:]
        /// Every combination that has no figure, with why. A `readFailure` or `ambiguous` row is not a missing measurement.
        var notDrawn: [Row] = []
    }
    struct Save: Codable, Equatable {
        var state: String
        var writer: String?
        var topicCreated = false
        var filesWritten = 0
        var problems: [String] = []
        /// Items taken over from the update before that nobody looked at again; the update marks them so.
        var carriedOver: [String]? = nil
        /// Items of the update before that are nowhere in this one.
        var leftOut: [String]? = nil
    }

    var schema = "spinlab.research-submit/v1"
    /// `pageVerified`, `pushed`, `savedLocally` (the Library has it, sending is unfinished), `localOnly` (kept on this
    /// machine; `reason` says why) or `notSaved` (nothing was written).
    var state: String
    /// Where it stopped: `figures`, `save`, `publish`, or `done`.
    var step: String
    var reason: String?
    var topicID: String?
    var updateID: String?
    /// The approved screening result that went out with this update (`--approve`).
    var screeningUpdateID: String? = nil
    var topicLink: String?
    var updateLink: String?
    /// What the calculation of this run came to, apart from `state`, which only says where the update is: `notRun` (nothing
    /// was selected), `done`, `partial` (an input could not be read), `nothingToDraw` or `failed`.
    var analysis = "notRun"
    /// Where the selection came from: `given` with the command, `evidence` (the Samples the draft names) or nil without one.
    var selection: String? = nil
    var figures: Figures?
    var inputs: Inputs?
    var coverage: Coverage?
    var save: Save?
    var publish: ResearchPublishResult?
    /// Unified sync state (#710) and page-readability status (#711 leaves this `"notVerified"`).
    var syncState: ResearchSyncState? = nil
    var pageReadable: String? = nil
    /// Evidence items that ended with no figure, with why: nothing was matched is not the same as nothing was drawn.
    var evidenceWithoutFigure: [EvidenceWithoutFigure] = []
    /// What is missing on this Mac when running the same command again will not help (for example the publish helper).
    var missing: String?
    /// Whether the same command run again can finish what is unfinished; nil when nothing is unfinished.
    var retryable: Bool?
    /// What can be done next, in words an agent can pass on.
    var next: [String] = []
    /// How long each step of this run took: `screening`, `figures`, `save`, `publish`.
    var stepSeconds: [String: Double]? = nil

    struct EvidenceWithoutFigure: Codable, Equatable {
        var evidenceID: String
        var reason: String
    }

    /// 0: finished as far as the authorization goes (`pageVerified`, or `localOnly` because nothing allows sending);
    /// 1: saved but the rest is unfinished, run the same command again (`pushed`, `savedLocally`); 4: saved, but something
    /// is missing here or refused and running again will not help (`missing` or `reason` says what); 3: nothing saved.
    var exitCode: Int32 {
        if ["pageVerified", "localOnly"].contains(state) { return 0 }
        guard ["pushed", "savedLocally"].contains(state) else { return 3 }
        return missing == nil && retryable != false ? 1 : 4
    }
}

/// The command behind `topics submit`; a type of its own so the agent command line stays small.
enum ResearchSubmitCommand {
    /// `topics submit --draft <draft.json> [--approve <label>] [--dataset|--source|--sample …] [--views …]`: the one entry for
    /// a research request. It draws the standard figures of the selection and lists the coverage (`analyze figures`), saves the
    /// update (`topics save`, directly or through the open app) and publishes the topic when an authorization matches
    /// (`topics publish`). `--approve` adds the screening result SpinLab showed last for that task
    /// (`ResearchScreenCommand.approval`), saved right before the draft and sent with it; with `--topic` and no draft, alone.
    /// It adds no calculation, store or publish path of its own, so each step is the command of the same name, and running it
    /// again with the same content finishes what is unfinished and adds nothing twice.
    static func run(arguments: [String], index: Int, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let words = try StrictArguments.parse(
            arguments, after: index, values: ["--draft", "--approve", "--tool-result", "--topic", "--dataset", "--source", "--sample", "--views", "--with", "--offset", "--library", "--out"], usage: InboxAgentCommandLine.topicsUsage
        )
        func misused(_ why: String) -> AppError { .validation("\(why). Usage: \(InboxAgentCommandLine.topicsUsage)") }
        let resultsAlone = words["--tool-result"] != nil
        guard words["--draft"] != nil || words["--approve"] != nil || resultsAlone else { throw misused("topics submit needs --draft <draft.json>, --approve <label>, both or --tool-result <id,…>") }
        guard !resultsAlone || (words["--draft"] == nil && words["--approve"] == nil && words["--topic"] != nil) else {
            throw misused("--tool-result goes with --topic alone; in a draft the ids stand in `toolResults`")
        }
        if words["--draft"] == nil, ["--dataset", "--source", "--sample", "--views", "--with", "--offset"].contains(where: { words[$0] != nil }) {
            throw misused("Without --draft, topics submit takes only --approve or --tool-result, and --topic")
        }
        func ids(_ name: String) -> [String] {
            (words[name] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var selection = ThreeOmegaReadOnlyAnalysis.Selection(datasetIDs: ids("--dataset"), sourceIDs: ids("--source"), sampleUIDs: ids("--sample"))
        let request = try ThreeOmegaStandardFigureRun.parseRequest(views: words["--views"], with: words["--with"], offset: words["--offset"])
        let (libraryRoot, output) = try InboxAgentCommandLine.libraryAndOutput(of: "topics submit", words: words, writes: true, environment: environment)
        let given = try words["--draft"].map(InboxAgentCommandLine.readDraft)
        if let named = words["--topic"], let given, given.topic.id != named { throw misused("--topic is not the topic.id of the draft") }
        let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: environment.lease)
        if let reason = service.layoutRefusal() { throw AppError.validation(reason) }
        try InboxAgentCommandLine.removeEarlierResult(at: output)

        var result = ResearchSubmitResult(state: "notSaved", step: "figures")
        result.selection = selection.isEmpty ? nil : "given"
        var figuresFolder: URL?
        let work = FileManager.default.temporaryDirectory.appending(path: "spinlab-research-submit-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: work) }
        if resultsAlone, let topicID = words["--topic"] {
            let saved = try appObstacle(libraryRoot: libraryRoot, environment: environment).map { ResearchSaveResult(state: "noAnswer", topicID: topicID, problems: [$0]) }
                ?? ResearchAddResults.save(ids("--tool-result"), to: topicID, service: service, environment: environment)
            return try send(saved, keptLocal: false, result: result, service: service, environment: environment, output: output)
        }

        // 0. What can be refused without a calculation is refused now. Then the screening result: it is refused when the data
        // changed since it was shown.
        if let given {
            let problems = try service.earlyProblems(of: given)
            if !problems.isEmpty {
                return try send(.init(state: "refused", topicID: given.topic.id, problems: problems), keptLocal: false, result: result, service: service, environment: environment, output: output)
            }
        }
        // The evidence names its Samples, so they need not be listed again. A draft without evidence stays judgement only, and one
        // that `topics save` stored before is that update: only its sending is finished.
        if selection.isEmpty, let given, !given.evidence.isEmpty, try !service.savedWithoutFigures(given) {
            selection.sampleUIDs = Set(given.evidence.map(\.sampleUID)).sorted()
            result.selection = "evidence"
        }
        // The screening and the figures can take minutes, so first whether the app that has the Library open would take the update.
        if let reason = try appObstacle(libraryRoot: libraryRoot, environment: environment) {
            return try send(.init(state: "noAnswer", topicID: given?.topic.id ?? words["--topic"], problems: [reason]), keptLocal: false, result: result, service: service, environment: environment, output: output)
        }
        let progress = AgentProgress(
            steps(approving: words["--approve"] != nil, drawing: given != nil && !selection.isEmpty), write: environment.progress
        )
        var approval: ResearchScreenCommand.Approval?
        if let label = words["--approve"] {
            guard let topicID = given?.topic.id ?? words["--topic"] else { throw misused("--approve needs the topic: topic.id in the draft, or --topic <id> without one") }
            progress.begin("screening")
            approval = try ResearchScreenCommand.approval(
                of: label, topicID: topicID, service: service, environment: environment, work: work.appending(path: "screening-run", directoryHint: .isDirectory),
                counting: progress.count
            )
        }
        guard var draft = given else {
            guard let approval else { throw misused("topics submit needs --draft <draft.json>, --approve <label> or both") }
            result.analysis = approval.analysis
            progress.begin("save")
            let saved = try saveAlone(approval, service: service, environment: environment)
            return try send(saved, keptLocal: false, result: result, service: service, environment: environment, progress: progress, output: output)
        }

        // 1. Figures and coverage. Without a selection the update is judgement only: nothing is analysed for the agent.
        if !selection.isEmpty {
            progress.begin("figures")
            do {
                let drawn = try drawFigures(
                    selection: selection, request: request, parameters: ["views": words["--views"] ?? "default", "with": words["--with"] ?? "none", "offset": words["--offset"] ?? "default"],
                    libraryRoot: libraryRoot, service: service, into: work.appending(path: "figures-run", directoryHint: .isDirectory),
                    counting: progress.count
                )
                let (set, report, folder) = (drawn.set, drawn.report, drawn.folder)
                draft.evidence = attachingFigures(to: draft.evidence, from: set.figures)
                result.evidenceWithoutFigure = withoutFigure(draft.evidence)
                figuresFolder = folder
                result.analysis = report.state
                result.figures = .init(
                    state: report.state, images: report.budget.actual.images, imageBytes: report.budget.actual.imageBytes,
                    dataBytes: report.budget.actual.dataBytes, seconds: report.elapsedSeconds
                )
                result.inputs = .init(
                    selected: set.inputs.selected, analyzed: set.inputs.analyzed, excluded: set.inputs.excluded, failed: set.inputs.failed,
                    notAnalyzed: set.inputs.items.filter { $0.status != .analyzed }
                )
                result.coverage = coverage(of: set.coverage, samples: report.samples)
            } catch {
                result.analysis = "failed"
                result.reason = "The standard figures could not be drawn: \(error.localizedDescription). Nothing was saved."
                result.retryable = true
                result.next = ["Run the same command again; if it fails again, report the reason."]
                return try finish(result, output: output)
            }
        }

        // 2. Save: directly, or through the app that holds the Library. 3. Send.
        progress.begin("save")
        let saved = try InboxAgentCommandLine.saveResearch(
            draft: draft, figures: figuresFolder, screening: approval?.toSave, libraryRoot: libraryRoot, service: service, environment: environment
        )
        try approval?.markPublished(saved.screeningUpdateID)
        result.screeningUpdateID = saved.screeningUpdateID ?? approval?.published
        return try send(saved, keptLocal: draft.localOnly == true, result: result, service: service, environment: environment, progress: progress, output: output)
    }

    private static func steps(approving: Bool, drawing: Bool) -> [AgentProgress.Step] {
        var steps: [AgentProgress.Step] = []
        if approving { steps.append(.init(key: "screening", text: "正在核对筛选结果")) }
        if drawing { steps.append(.init(key: "figures", text: "正在画图")) }
        return steps + [AgentProgress.Step(key: "save", text: "正在保存"), AgentProgress.Step(key: "publish", text: "正在发布并检查网页")]
    }

    /// Asked before anything is calculated: why the app that has this Library open would not save the result; nil when nothing
    /// is in the way.
    static func appObstacle(libraryRoot: URL, environment: InboxAgentCommandLine.Environment) throws -> String? {
        guard environment.lease.appSeemsToHold(libraryRoot) else { return nil }
        let requests = environment.topicSaveRequestsDirectory ?? ResearchTopicSaveQueue.defaultRequestsDirectory(isolation: environment.isolation)
        if try ResearchTopicSaveQueue.appTakesRequests(for: libraryRoot, requestsDirectory: requests, timeout: environment.topicSaveWaitTimeout) { return nil }
        // The lock decides, not the name in its file: when it is free there is nobody to wait for.
        defer { environment.lease.release() }
        guard case .readOnly = LibraryOpenGuard.acquire(environment.lease, rootURL: libraryRoot), LibraryOpenGuard.blockReason(rootURL: libraryRoot) == nil else { return nil }
        return "SpinLab has this Library open but does not answer, so nothing could be saved. Nothing was calculated or written. It was probably updated while it was open, or it hangs: quit SpinLab (⌘Q; closing its window is not enough), open it again and repeat the command."
    }

    /// An approved result without an analysis is an update of its own; approved before, it is not saved twice and only its
    /// sending is finished.
    private static func saveAlone(
        _ approval: ResearchScreenCommand.Approval, service: ResearchTopicService, environment: InboxAgentCommandLine.Environment
    ) throws -> ResearchSaveResult {
        guard let screening = approval.toSave else {
            return .init(state: "alreadyStored", topicID: approval.topicID, updateID: approval.published, writer: "command")
        }
        let saved = try InboxAgentCommandLine.saveResearch(
            draft: screening.draft, figures: screening.figuresFolder, libraryRoot: service.rootURL, service: service, environment: environment
        )
        if ["saved", "alreadyStored"].contains(saved.state) { try approval.markPublished(saved.updateID) }
        return saved
    }

    /// The end of every command that saved an update: reports the save and sends the topic when an authorization matches.
    static func send(
        _ saved: ResearchSaveResult, keptLocal: Bool, result started: ResearchSubmitResult, service: ResearchTopicService,
        environment: InboxAgentCommandLine.Environment, progress: AgentProgress? = nil, output: URL?
    ) throws -> (output: String?, exitCode: Int32) {
        let libraryRoot = service.rootURL
        var result = started
        result.step = "save"
        result.save = .init(
            state: saved.state, writer: saved.writer, topicCreated: saved.topicCreated, filesWritten: saved.written.count, problems: saved.problems,
            carriedOver: saved.carriedOver, leftOut: saved.leftOut
        )
        result.topicID = saved.topicID
        result.updateID = saved.updateID
        guard ["saved", "alreadyStored"].contains(saved.state), let topicID = saved.topicID else {
            result.reason = saved.problems.first ?? "The update was not saved (\(saved.state))."
            result.stepSeconds = progress?.finish()
            return try finish(result, output: output)
        }

        // Sync when eligible: if the open app saved it, observe the app's sync; otherwise run the one coordinator here.
        result.step = "publish"
        progress?.begin("publish")
        let syncStore = InboxAgentCommandLine.syncStore(environment)
        var published: ResearchPublishResult
        if saved.writer == "app" {
            if saved.syncState == ResearchSyncState.savedHere.rawValue, let note = saved.syncNote {
                published = .init(
                    state: "localOnly", topicID: topicID, updateID: saved.updateID,
                    reason: note, syncState: .savedHere, pageReadable: "notVerified"
                )
            } else {
                published = waitForAppSync(
                    topicID: topicID,
                    updateID: saved.updateID,
                    syncStore: syncStore,
                    knownPaths: ([
                        libraryRoot.path,
                        InboxAgentCommandLine.webRepoURL(environment)?.path,
                        syncStore.directory.path,
                        InboxAgentCommandLine.scopeStore(environment).workDirectory.path
                    ] as [String?]).compactMap { $0 },
                    // The app pushes, waits for the site and checks the page; its helper may take 300 s for that
                    // (`processTimeoutSeconds`). Giving up earlier called a publish that was going well unfinished.
                    timeout: max(5, environment.researchPublishVerifySeconds * 5 + 15)
                )
            }
        } else if saved.syncHoldReason == ResearchSyncHoldReason.decisionUnrecorded.rawValue {
            published = ResearchSyncDecision.unrecordedPublishResult(topicID: topicID, updateID: saved.updateID)
            if let note = saved.syncNote { published.reason = note }
        } else {
            published = try ResearchTopicSyncCoordinator.publishTopic(
                topicID: topicID,
                service: service,
                scopeStore: InboxAgentCommandLine.scopeStore(environment),
                syncStore: syncStore,
                publisher: InboxAgentCommandLine.topicPublisher(library: libraryRoot, service: service, environment: environment)
            )
        }
        result.stepSeconds = progress?.finish()
        result.publish = published
        result.pageReadable = published.pageReadable ?? "notVerified"
        result.syncState = published.syncState ?? ResearchTopicPublisher.syncState(for: published.state, pageReadable: result.pageReadable)
        result.state = published.state == "refused" ? "savedLocally" : published.state
        result.reason = published.reason
        result.missing = published.missing
        switch result.state {
        case "localOnly":
            if keptLocal {
                result.next = ["Kept local on this Mac (`localOnly`). A person can release it from SpinLab's Publish page."]
            } else if published.holdReason == .heldBack || published.holdReason == .decisionUnrecorded {
                result.next = ["Nothing left this Mac. A person can release a held-back update from SpinLab's Publish page."]
            } else {
                result.next = ["Nothing left this Mac. Only a person can confirm publish authorization in SpinLab's Publish page."]
            }
        case "savedLocally", "pushed":
            if published.accessDenied == true {
                result.retryable = false
                result.next = ["Check Cloudflare Access and the desktop credential before verifying this update again."]
            } else if published.missing != nil {
                result.next = ["Saved here. Sending needs what `missing` names; running the same command again will not help."]
            } else if published.state == "refused" {
                result.retryable = false
                result.next = ["Saved here, sending was refused: read `reason`; running the same command again will not change it."]
            } else {
                result.retryable = true
                let bgActive = BackgroundPhoneIntake.isRecentlyActive(isolation: environment.isolation)
                if saved.writer == "app" || bgActive {
                    result.next = ["Sync is pending; run the same command again or `topics publish --topic \(topicID) --library <folder>` to finish sending without storing anything twice."]
                } else {
                    result.next = ["Sync is pending (no background collector is running). Run `topics publish --topic \(topicID) --library <folder>` or open SpinLab to finish sending."]
                }
            }
        default: break
        }
        if let leftOut = saved.leftOut, !leftOut.isEmpty {
            result.next.append("The update before held items this one does not name (`save.leftOut`). If that was not meant, save a correction that carries them.")
        }
        if let link = published.topicLink, let updateID = saved.updateID {
            result.topicLink = link
            result.updateLink = "\(link)&update=\(updateID)"
        }
        if ["pageVerified", "localOnly"].contains(result.state) { result.step = "done" }
        return try finish(result, output: output)
    }

    static func waitForAppSync(
        topicID: String,
        updateID: String?,
        syncStore: ResearchTopicSyncStore,
        knownPaths: [String] = [],
        timeout: TimeInterval
    ) -> ResearchPublishResult {
        let deadline = Date().addingTimeInterval(timeout)
        let redactPaths = knownPaths + [syncStore.directory.path]
        var lastReadError: String?
        while Date() < deadline {
            do {
                if let record = try syncStore.record(for: topicID),
                   let updateID,
                   record.latestUpdateID == updateID {
                    switch record.syncState {
                    case .savedHere:
                        return .init(
                            state: "localOnly", topicID: topicID, updateID: updateID,
                            reason: record.lastError, syncState: .savedHere, pageReadable: "notVerified",
                            holdReason: record.holdReason
                        )
                    case .onlineDataMatches, .pageReadable:
                        if record.syncedUpdateID == updateID {
                            let readable = record.pageReadableVerified ? "readable" : record.pageReadableStatus ?? "notVerified"
                            return .init(
                                state: "pageVerified", topicID: topicID, updateID: updateID,
                                topicLink: record.topicLink, updateLink: record.updateLink,
                                reason: record.pageReadableVerified ? nil : record.lastError,
                                syncState: record.syncState, pageReadable: readable
                            )
                        }
                    case .pushed:
                        if record.lastAttemptAt != nil {
                            return .init(
                                state: "pushed", topicID: topicID, updateID: updateID,
                                topicLink: record.topicLink, updateLink: record.updateLink,
                                reason: record.lastError, accessDenied: record.pendingUpdateID == nil, syncState: .pushed, pageReadable: "notVerified"
                            )
                        }
                    case .syncPending:
                        if record.lastAttemptAt != nil, let err = record.lastError {
                            return .init(
                                state: "savedLocally", topicID: topicID, updateID: updateID,
                                reason: err, syncState: .syncPending, pageReadable: "notVerified"
                            )
                        }
                    }
                }
                lastReadError = nil
            } catch {
                lastReadError = ResearchTopicPublisher.redactErrorText(error.localizedDescription, knownPaths: redactPaths)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if let lastReadError {
            return ResearchSyncDecision.unrecordedPublishResult(topicID: topicID, updateID: updateID, detail: lastReadError)
        }
        do {
            if let latest = try syncStore.record(for: topicID),
               let updateID,
               latest.latestUpdateID == updateID {
                return .init(
                    state: "savedLocally", topicID: topicID, updateID: updateID,
                    reason: latest.lastError ?? "Sync is pending in SpinLab.",
                    syncState: latest.syncState, pageReadable: "notVerified",
                    holdReason: latest.holdReason
                )
            }
        } catch {
            let redacted = ResearchSyncDecision.redactedError(error, knownPaths: redactPaths)
            return ResearchSyncDecision.unrecordedPublishResult(topicID: topicID, updateID: updateID, detail: redacted)
        }
        return ResearchSyncDecision.unrecordedPublishResult(topicID: topicID, updateID: updateID)
    }

    private static func finish(_ result: ResearchSubmitResult, output: URL?) throws -> (output: String?, exitCode: Int32) {
        let data = try ResearchTopicStore.makeEncoder().encode(result)
        guard let output else { return (String(decoding: data, as: UTF8.self), result.exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, result.exitCode)
    }

    /// The figures of a selection as SpinLab draws them, with `figures.json` next to them, each figure carrying its origin
    /// (tool, method, parameters, hashes and seal). The one place that makes a figure folder the save step accepts.
    static func drawFigures(
        selection: ThreeOmegaReadOnlyAnalysis.Selection, request: ThreeOmegaStandardFigureSet.Request, parameters: [String: String],
        libraryRoot: URL, service: ResearchTopicService, into folder: URL, counting: ((Int, Int) -> Void)? = nil
    ) throws -> (set: ResearchFigureSet, report: ThreeOmegaStandardFigureContract.Report, folder: URL) {
        let report = try ThreeOmegaStandardFigureRun.run(
            selection: selection, request: request, rootURL: libraryRoot, service: service.assets, outputFolder: folder, counting: counting
        )
        return (try seal(folder, parameters: parameters, keyURL: service.figureSealKeyURL), report, folder)
    }

    static func seal(_ folder: URL, parameters: [String: String], keyURL: URL) throws -> ResearchFigureSet {
        var signedParameters = parameters
        signedParameters["harmonicReport"] = "v1"
        return try sealedFigureSet(in: folder, parameters: signedParameters, keyURL: keyURL)
    }

    /// The figure set SpinLab drew into `folder` earlier, when the set and every picture still are what it sealed; nil
    /// otherwise, so that they are drawn again.
    static func intactFigures(in folder: URL, keyURL: URL) -> ResearchFigureSet? {
        func file(_ name: String) -> Data? { try? Data(contentsOf: folder.appending(path: name)) }
        guard let data = file("figures.json"), let seal = file(ResearchFigureSeal.setSealFileName),
              let key = try? ResearchFigureSeal.key(at: keyURL, create: false), Data(ResearchFigureSeal.seal(ofSet: data, key: key).utf8) == seal,
              let set = try? JSONDecoder().decode(ResearchFigureSet.self, from: data) else { return nil }
        let intact = set.figures.allSatisfy { figure in
            guard let image = file(figure.image), let values = file(figure.data) else { return false }
            return ResearchFigureSeal.problem(for: figure, image: image, data: values, key: key, requireSeal: true) == nil
        }
        return intact ? set : nil
    }

    /// `report.json` of a figures run as the figure set the save step reads: the schema, and every figure with its origin and
    /// seal. Written as `figures.json` next to the files. Nothing but SpinLab's own run reaches the key.
    static func sealedFigureSet(in folder: URL, parameters: [String: String], keyURL: URL) throws -> ResearchFigureSet {
        let reportData = try Data(contentsOf: folder.appending(path: ThreeOmegaStandardFigureRun.reportFileName))
        var set = try JSONDecoder().decode(ResearchFigureSet.self, from: reportData)
        set.schema = ResearchContract.figureSetSchema
        guard let key = try ResearchFigureSeal.key(at: keyURL, create: true) else {
            throw AppError.validation("The key that marks SpinLab's figures could not be made.")
        }
        try ResearchFigureSeal.sign(&set, folder: folder, tool: "topics submit", parameters: parameters, key: key)
        let data = try ResearchTopicStore.makeEncoder().encode(set)
        try data.write(to: folder.appending(path: "figures.json"))
        try Data(ResearchFigureSeal.seal(ofSet: data, key: key).utf8).write(to: folder.appending(path: ResearchFigureSeal.setSealFileName))
        return set
    }

    /// Evidence that still names no figure after the loop figures were attached, and why none matched.
    static func withoutFigure(_ evidence: [ResearchEvidence]) -> [ResearchSubmitResult.EvidenceWithoutFigure] {
        evidence.filter(\.figures.isEmpty).map { item in
            let reason = item.harmonic != nil
                ? "No drawn loop figure of this Sample and harmonic matched it, by temperature (within \(ResearchEvidenceTolerance.temperatureK) K) and device or, when one of them is left out, by Dataset; see coverage.notDrawn for why a combination has no figure."
                : "The evidence item has no harmonic, so no figure was matched; name the figures or give it."
            return .init(evidenceID: item.id, reason: reason)
        }
    }

    /// Evidence that names no figure gets the loop figures of the same Sample, harmonic and temperature that show its device, so the draft
    /// needs no figure id (the ids exist only once SpinLab has drawn them). A draft that leaves device or temperature to SpinLab gets
    /// the loop figures of that harmonic drawn from its Dataset. Evidence that names figures keeps its own.
    static func attachingFigures(to evidence: [ResearchEvidence], from figures: [ResearchFigure]) -> [ResearchEvidence] {
        evidence.map { item in
            guard item.figures.isEmpty, let harmonic = item.harmonic else { return item }
            let datasets = Set(item.datasets.map(\.id))
            var item = item
            item.figures = figures.filter { figure in
                guard figure.kind == .loopOverlay, figure.sampleUID == item.sampleUID, figure.harmonic == harmonic else { return false }
                guard let temperature = item.temperatureK, let device = item.device else { return figure.datasets.contains { datasets.contains($0.id) } }
                return (figure.device == device || figure.devices?.contains(device) == true)
                    && ResearchEvidenceTolerance.sameTemperature(figure.temperatureK ?? -1e9, temperature)
            }.map(\.id)
            return item
        }
    }

    private static func coverage(of rows: [ResearchCoverage], samples: [ThreeOmegaStandardFigureContract.SampleInfo]) -> ResearchSubmitResult.Coverage {
        var out = ResearchSubmitResult.Coverage(total: rows.count)
        let names = Dictionary(samples.map { ($0.uid, $0.name) }, uniquingKeysWith: { first, _ in first })
        for row in rows {
            out.byState[row.state.rawValue, default: 0] += 1
            if row.state != .drawn {
                out.notDrawn.append(.init(
                    sample: names[row.sampleUID] ?? row.sampleUID, sampleUID: row.sampleUID, temperatureK: row.temperatureK,
                    harmonic: row.harmonic, device: row.device, state: row.state.rawValue, reason: row.reason
                ))
            }
        }
        return out
    }
}
