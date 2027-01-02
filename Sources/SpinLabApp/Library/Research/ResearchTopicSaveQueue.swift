import Foundation
import SpinLabCore

/// Request payload written by `--inbox-agent topics save` when another SpinLab process holds the Library writable.
struct ResearchSaveRequest: Codable, Equatable, Sendable {
    /// v2: the app that saves computes the evidence numbers itself (#692). An open app from before that would store what the
    /// agent typed, so it must not pick the request up: it skips every other version and the command gets no answer.
    /// v3: the draft can carry a screening result, which an older app would drop.
    /// v4: a screening result can come with the draft, which an older app would leave out.
    /// v5: the draft can name analysis tool results, which an older app would drop.
    /// v6: the draft can add such results alone, which an older app would refuse for want of a claim.
    static let schemaVersion = "spinlab.research-save-request/v6"
    var schema = schemaVersion
    var requestID: String
    var libraryRoot: String
    var createdAt: String
    var draft: ResearchDraft
    var hasFigures: Bool
    /// The approved screening result to save right before `draft`, and whether it has figures.
    var screening: ResearchDraft? = nil
    var hasScreeningFigures: Bool? = nil
}

/// File-based handoff between `--inbox-agent topics save` and an already-open SpinLab app (#666 part E).
///
/// Requests live outside the Library in SpinLab's own data folder (or the isolated config directory in an isolated
/// launch) so isolated and ordinary processes never see each other's requests. Every transition uses atomic
/// same-directory renames:
///
///     .staging-<id>/  ──rename──▶  pending-<id>/  ──rename (app claims)──▶  processing-<id>/
///                                       │                                          │
///                              rename (withdraw)                            writes .response-<id>.tmp
///                                       ▼                                   ──rename──▶ done-<id>.json
///                                .withdrawn-<id>/ (deleted)
///
/// Before a long calculation a command asks whether the app would take a request (`appTakesRequests`): it puts down
/// `asking-<id>.json`, and an app that holds the Library and knows this request schema renames it to `listening-<id>.json`.
///
/// Only the process holding `LibraryWriteLease.holdsWritableLease(for:)` claims a request, and it re-validates
/// everything from the handed-over files through `ResearchTopicService.save`.
enum ResearchTopicSaveQueue {
    static let folderName = "research-save-requests"
    /// How long a command waits for the open app to claim its request. The app looks about once a second, so this
    /// covers many looks.
    static let defaultTimeout: TimeInterval = 15.0
    /// Once the app has claimed the request the command waits for the answer this long: a full standard figure set
    /// is validated and written by the app, which can take minutes.
    static let defaultProcessingLimit: TimeInterval = 600.0
    static let defaultPollInterval: TimeInterval = 0.05
    /// How often the open app looks for requests.
    static let appPollInterval: Duration = .seconds(1)
    /// Longer than the processing limit, so a request that is still being written is never cleaned up.
    static let staleMaxAge: TimeInterval = 1800.0

    static func defaultRequestsDirectory(
        isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active,
        fileManager: FileManager = .default
    ) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
        return AppInternalPaths.userDataDirectory(in: appSupport, isolation: isolation)
            .appending(path: folderName, directoryHint: .isDirectory)
    }

    // MARK: - Command side (ask, submit & wait)

    /// What a command asks before it calculates anything.
    struct Question: Codable {
        var schema = ResearchSaveRequest.schemaVersion
        var libraryRoot: String
    }

    /// Whether the app that holds this Library takes a request now. An app from before an update does not know the schema, and
    /// one that hangs answers nothing. An app that is busy with another request answers all the same (`runLoop`).
    static func appTakesRequests(
        for libraryRoot: URL, requestsDirectory: URL, timeout: TimeInterval = defaultTimeout,
        pollInterval: TimeInterval = defaultPollInterval, fileManager: FileManager = .default
    ) throws -> Bool {
        try fileManager.createDirectory(at: requestsDirectory, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let asking = requestsDirectory.appending(path: "asking-\(id).json")
        let listening = requestsDirectory.appending(path: "listening-\(id).json")
        defer {
            for url in [asking, listening] where fileManager.fileExists(atPath: url.path) {
                removeBestEffort(url, context: "question to the open app", fileManager: fileManager)
            }
        }
        let question = Question(libraryRoot: LibraryWriteLease.canonicalPath(of: libraryRoot))
        try AtomicFileWriter.writeInExistingDirectory(ResearchTopicStore.makeEncoder().encode(question), to: asking)
        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        while Date() < deadline {
            if fileManager.fileExists(atPath: listening.path) { return true }
            Thread.sleep(forTimeInterval: pollInterval)
        }
        return fileManager.fileExists(atPath: listening.path)
    }

    static func submitAndWait(
        draft: ResearchDraft,
        figuresFolder: URL?,
        screening: ResearchScreeningSave? = nil,
        libraryRoot: URL,
        requestsDirectory: URL,
        timeout: TimeInterval = defaultTimeout,
        processingLimit: TimeInterval = defaultProcessingLimit,
        pollInterval: TimeInterval = defaultPollInterval,
        fileManager: FileManager = .default
    ) throws -> ResearchSaveResult {
        try fileManager.createDirectory(at: requestsDirectory, withIntermediateDirectories: true)
        cleanupStale(in: requestsDirectory, fileManager: fileManager)

        let requestID = UUID().uuidString.lowercased()
        let stagingURL = requestsDirectory.appending(path: ".staging-\(requestID)", directoryHint: .isDirectory)
        let pendingURL = requestsDirectory.appending(path: "pending-\(requestID)", directoryHint: .isDirectory)
        let processingURL = requestsDirectory.appending(path: "processing-\(requestID)", directoryHint: .isDirectory)
        let withdrawnURL = requestsDirectory.appending(path: ".withdrawn-\(requestID)", directoryHint: .isDirectory)
        let doneURL = requestsDirectory.appending(path: "done-\(requestID).json", directoryHint: .notDirectory)

        if fileManager.fileExists(atPath: stagingURL.path) {
            removeBestEffort(stagingURL, context: "stale staging folder", fileManager: fileManager)
        }
        do {
            try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
            if let figuresFolder {
                let targetFigures = stagingURL.appending(path: "figures", directoryHint: .isDirectory)
                try fileManager.copyItem(at: figuresFolder, to: targetFigures)
            }
            if let folder = screening?.figuresFolder {
                try fileManager.copyItem(at: folder, to: stagingURL.appending(path: "screening-figures", directoryHint: .isDirectory))
            }
            let request = ResearchSaveRequest(
                requestID: requestID,
                libraryRoot: LibraryWriteLease.canonicalPath(of: libraryRoot),
                createdAt: ISO8601DateFormatter().string(from: Date()),
                draft: draft,
                hasFigures: figuresFolder != nil,
                screening: screening?.draft,
                hasScreeningFigures: screening.map { $0.figuresFolder != nil }
            )
            let encoder = ResearchTopicStore.makeEncoder()
            try AtomicFileWriter.writeInExistingDirectory(encoder.encode(request), to: stagingURL.appending(path: "request.json"))
            try fileManager.moveItem(at: stagingURL, to: pendingURL)
        } catch {
            removeBestEffort(stagingURL, context: "aborted staging folder", fileManager: fileManager)
            throw error
        }

        // Until the app claims the request the wait is `timeout`; once it has (`processing-<id>` exists) the command
        // waits for the answer up to `processingLimit`, and never withdraws a request the app is writing.
        var deadline = Date().addingTimeInterval(max(0.05, timeout))
        var claimed = false
        while Date() < deadline {
            if let result = takeDoneResult(at: doneURL, fileManager: fileManager) { return result }
            if !claimed, fileManager.fileExists(atPath: processingURL.path) {
                claimed = true
                deadline = Date().addingTimeInterval(max(0.05, processingLimit))
            }
            Thread.sleep(forTimeInterval: pollInterval)
        }

        if !claimed {
            // Not claimed: withdraw the pending folder atomically before giving up.
            do {
                try fileManager.moveItem(at: pendingURL, to: withdrawnURL)
                removeBestEffort(withdrawnURL, context: "withdrawn request folder", fileManager: fileManager)
                return ResearchSaveResult(
                    state: "noAnswer",
                    topicID: draft.topic.id,
                    problems: ["SpinLab has this Library open but did not pick up the request within \(Int(max(1, timeout.rounded())))s. Nothing was written. If SpinLab was updated while it was open, quit it (⌘Q), open it again and repeat the command."]
                )
            } catch {
                AppLogger.shared.info(.library, "Pending research save request was already claimed before withdrawal", metadata: [
                    "requestID": requestID,
                    "reason": error.localizedDescription
                ])
                // Claimed right at the deadline: wait for its answer like any claimed request.
                let graceDeadline = Date().addingTimeInterval(max(0.05, processingLimit))
                while Date() < graceDeadline {
                    if let result = takeDoneResult(at: doneURL, fileManager: fileManager) { return result }
                    Thread.sleep(forTimeInterval: pollInterval)
                }
            }
        }
        if let result = takeDoneResult(at: doneURL, fileManager: fileManager) { return result }
        return ResearchSaveResult(
            state: "noAnswer",
            topicID: draft.topic.id,
            problems: ["SpinLab claimed the save request but did not finish within \(Int(max(1, processingLimit.rounded())))s. Repeat the command to check or finish: the same content is never stored twice."]
        )
    }

    private static func takeDoneResult(at doneURL: URL, fileManager: FileManager) -> ResearchSaveResult? {
        guard fileManager.fileExists(atPath: doneURL.path) else { return nil }
        defer { removeBestEffort(doneURL, context: "completed response file", fileManager: fileManager) }
        do {
            let data = try Data(contentsOf: doneURL)
            return try JSONDecoder().decode(ResearchSaveResult.self, from: data)
        } catch {
            AppLogger.shared.warning(.library, "Failed to read research save response", metadata: [
                "path": doneURL.path,
                "error": error.localizedDescription
            ])
            return nil
        }
    }

    // MARK: - App side (claim, re-validate, save, respond)

    /// Processes at most one pending request whose target Library is currently held writable by `lease`.
    /// Returns `true` if a request was claimed and answered.
    @discardableResult
    static func processNext(
        requestsDirectory: URL,
        lease: LibraryWriteLease,
        assets: LibraryAssetService,
        filling: any ResearchEvidenceFilling,
        fileManager: FileManager = .default,
        shouldKeepLocal: (@Sendable (ResearchDraft, URL) -> Bool)? = nil,
        onSaved: (@Sendable (inout ResearchSaveResult, ResearchDraft, URL) -> Void)? = nil
    ) -> Bool {
        guard fileManager.fileExists(atPath: requestsDirectory.path) else { return false }
        cleanupStale(in: requestsDirectory, fileManager: fileManager)

        let entries: [String]
        do {
            entries = try fileManager.contentsOfDirectory(atPath: requestsDirectory.path)
        } catch {
            AppLogger.shared.warning(.library, "Failed to list research save requests directory", metadata: [
                "path": requestsDirectory.path,
                "error": error.localizedDescription
            ])
            return false
        }
        answerQuestions(entries, in: requestsDirectory, lease: lease, fileManager: fileManager)
        for name in entries.sorted() where name.hasPrefix("pending-") {
            let requestID = String(name.dropFirst("pending-".count))
            guard !requestID.isEmpty else { continue }
            let pendingURL = requestsDirectory.appending(path: name, directoryHint: .isDirectory)
            let peek: ResearchSaveRequest
            do {
                let peekData = try Data(contentsOf: pendingURL.appending(path: "request.json"))
                peek = try JSONDecoder().decode(ResearchSaveRequest.self, from: peekData)
            } catch {
                AppLogger.shared.warning(.library, "Skipping unreadable pending research save request", metadata: [
                    "requestID": requestID,
                    "error": error.localizedDescription
                ])
                continue
            }
            guard peek.schema == ResearchSaveRequest.schemaVersion else { continue }
            let targetRoot = URL(fileURLWithPath: peek.libraryRoot, isDirectory: true)
            guard lease.holdsWritableLease(for: targetRoot) else { continue }

            let processingURL = requestsDirectory.appending(path: "processing-\(requestID)", directoryHint: .isDirectory)
            do {
                try fileManager.moveItem(at: pendingURL, to: processingURL)
            } catch {
                // Withdrawn or claimed concurrently; never touch it.
                AppLogger.shared.info(.library, "Research save request was withdrawn or claimed before app claim", metadata: [
                    "requestID": requestID,
                    "reason": error.localizedDescription
                ])
                continue
            }
            defer { removeBestEffort(processingURL, context: "claimed request folder", fileManager: fileManager) }

            var outcome = executeClaimed(processingURL: processingURL, lease: lease, assets: assets, filling: filling, fileManager: fileManager, shouldKeepLocal: shouldKeepLocal)
            if ["saved", "alreadyStored"].contains(outcome.result.state), let draft = outcome.draft, let targetRoot = outcome.libraryRoot {
                onSaved?(&outcome.result, draft, targetRoot)
            }
            writeResponse(outcome.result, requestID: requestID, in: requestsDirectory, fileManager: fileManager)
            return true
        }
        return false
    }

    /// Answers the questions among the entries of the requests folder. One of another version, or about a Library this app does
    /// not hold, stays unanswered.
    private static func answerQuestions(_ entries: [String], in requestsDirectory: URL, lease: LibraryWriteLease, fileManager: FileManager = .default) {
        for name in entries where name.hasPrefix("asking-") {
            let asking = requestsDirectory.appending(path: name)
            do {
                let question = try JSONDecoder().decode(Question.self, from: Data(contentsOf: asking))
                guard question.schema == ResearchSaveRequest.schemaVersion,
                      lease.holdsWritableLease(for: URL(fileURLWithPath: question.libraryRoot, isDirectory: true)) else { continue }
                try fileManager.moveItem(at: asking, to: requestsDirectory.appending(path: "listening-" + name.dropFirst("asking-".count)))
            } catch {
                // Usually the command has given up and taken its question back.
                AppLogger.shared.info(.library, "A question of a command was not answered", metadata: ["name": name, "reason": error.localizedDescription])
            }
        }
    }

    private static func executeClaimed(
        processingURL: URL,
        lease: LibraryWriteLease,
        assets: LibraryAssetService,
        filling: any ResearchEvidenceFilling,
        fileManager: FileManager,
        shouldKeepLocal: (@Sendable (ResearchDraft, URL) -> Bool)?
    ) -> (result: ResearchSaveResult, draft: ResearchDraft?, libraryRoot: URL?) {
        do {
            let requestData = try Data(contentsOf: processingURL.appending(path: "request.json"))
            let request = try JSONDecoder().decode(ResearchSaveRequest.self, from: requestData)
            guard request.schema == ResearchSaveRequest.schemaVersion else {
                return (ResearchSaveResult(state: "refused", problems: ["Unsupported research save request schema."]), nil, nil)
            }
            let targetRoot = URL(fileURLWithPath: request.libraryRoot, isDirectory: true)
            let figuresURL: URL? = request.hasFigures
                ? processingURL.appending(path: "figures", directoryHint: .isDirectory)
                : nil
            let screening = request.screening.map { draft in
                ResearchScreeningSave(draft: draft, figuresFolder: request.hasScreeningFigures == true
                    ? processingURL.appending(path: "screening-figures", directoryHint: .isDirectory) : nil)
            }
            let service = ResearchTopicService(
                rootURL: targetRoot,
                assets: assets,
                lease: lease,
                writer: "app",
                fileManager: fileManager
            )
            let keepLocal = shouldKeepLocal?(request.draft, targetRoot)
            let result = try service.save(draft: request.draft, figuresFolder: figuresURL, screening: screening, keepLocal: keepLocal, filling: filling)
            return (result, request.draft, targetRoot)
        } catch {
            return (ResearchSaveResult(state: "refused", problems: [error.localizedDescription]), nil, nil)
        }
    }

    private static func writeResponse(
        _ result: ResearchSaveResult,
        requestID: String,
        in requestsDirectory: URL,
        fileManager: FileManager
    ) {
        let tempURL = requestsDirectory.appending(path: ".response-\(requestID).tmp", directoryHint: .notDirectory)
        let doneURL = requestsDirectory.appending(path: "done-\(requestID).json", directoryHint: .notDirectory)
        do {
            let data = try ResearchTopicStore.makeEncoder().encode(result)
            try AtomicFileWriter.writeInExistingDirectory(data, to: tempURL)
            if fileManager.fileExists(atPath: doneURL.path) {
                removeBestEffort(doneURL, context: "existing response file", fileManager: fileManager)
            }
            try fileManager.moveItem(at: tempURL, to: doneURL)
        } catch {
            AppLogger.shared.warning(.library, "Failed to write research save response", metadata: [
                "requestID": requestID,
                "error": error.localizedDescription
            ])
            removeBestEffort(tempURL, context: "temporary response file", fileManager: fileManager)
        }
    }

    /// Background polling loop for `--inbox-agent topics save` requests while the app holds a Library writable (#666).
    static func runLoop(
        filling: any ResearchEvidenceFilling,
        requestsDirectory: URL = defaultRequestsDirectory(),
        lease: LibraryWriteLease = .shared,
        pollInterval: Duration = appPollInterval,
        shouldKeepLocal: (@Sendable (ResearchDraft, URL) -> Bool)? = nil,
        onSaved: (@Sendable (inout ResearchSaveResult, ResearchDraft, URL) -> Void)? = nil
    ) async {
        let assets = LibraryAssetService(libraryStore: LibraryStore())
        // A save can take minutes, and a question that waits for it would look like an app that hangs.
        async let answering: Void = answerLoop(requestsDirectory: requestsDirectory, lease: lease, pollInterval: pollInterval)
        while !Task.isCancelled {
            while !Task.isCancelled && processNext(
                requestsDirectory: requestsDirectory,
                lease: lease,
                assets: assets,
                filling: filling,
                shouldKeepLocal: shouldKeepLocal,
                onSaved: onSaved
            ) {}
            try? await Task.sleep(for: pollInterval)
        }
        await answering
    }

    private static func answerLoop(requestsDirectory: URL, lease: LibraryWriteLease, pollInterval: Duration) async {
        while !Task.isCancelled {
            do {
                answerQuestions(try FileManager.default.contentsOfDirectory(atPath: requestsDirectory.path), in: requestsDirectory, lease: lease)
            } catch CocoaError.fileReadNoSuchFile {
                // No command has asked for anything yet.
            } catch {
                AppLogger.shared.warning(.library, "Failed to look for questions of commands", metadata: ["path": requestsDirectory.path, "error": error.localizedDescription])
            }
            try? await Task.sleep(for: pollInterval)
        }
    }

    static func cleanupStale(
        in requestsDirectory: URL,
        maxAge: TimeInterval = staleMaxAge,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) {
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: requestsDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: []
            )
        } catch {
            AppLogger.shared.warning(.library, "Failed to scan research save requests for stale cleanup", metadata: [
                "path": requestsDirectory.path,
                "error": error.localizedDescription
            ])
            return
        }
        for url in entries {
            let name = url.lastPathComponent
            let isQueueEntry = name.hasPrefix(".staging-")
                || name.hasPrefix("pending-")
                || name.hasPrefix("processing-")
                || name.hasPrefix(".withdrawn-")
                || name.hasPrefix(".response-")
                || name.hasPrefix("done-")
                || name.hasPrefix("asking-")
                || name.hasPrefix("listening-")
            guard isQueueEntry else { continue }
            do {
                let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
                guard let modified = values.contentModificationDate else { continue }
                if now.timeIntervalSince(modified) > maxAge {
                    removeBestEffort(url, context: "stale research save entry", fileManager: fileManager)
                }
            } catch {
                AppLogger.shared.warning(.library, "Failed to read modification date for stale research save entry", metadata: [
                    "path": url.path,
                    "error": error.localizedDescription
                ])
            }
        }
    }

    private static func removeBestEffort(_ url: URL, context: String, fileManager: FileManager) {
        do {
            try fileManager.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // Already removed concurrently.
        } catch {
            AppLogger.shared.warning(.library, "Failed to remove \(context)", metadata: [
                "path": url.path,
                "error": error.localizedDescription
            ])
        }
    }
}
