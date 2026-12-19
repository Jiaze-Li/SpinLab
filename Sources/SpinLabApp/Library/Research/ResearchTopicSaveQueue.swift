import Foundation
import SpinLabCore

/// Request payload written by `--inbox-agent topics save` when another SpinLab process holds the Library writable.
struct ResearchSaveRequest: Codable, Equatable, Sendable {
    static let schemaVersion = "spinlab.research-save-request/v1"
    var schema = schemaVersion
    var requestID: String
    var libraryRoot: String
    var createdAt: String
    var draft: ResearchDraft
    var hasFigures: Bool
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
/// Only the process holding `LibraryWriteLease.holdsWritableLease(for:)` claims a request, and it re-validates
/// everything from the handed-over files through `ResearchTopicService.save`.
enum ResearchTopicSaveQueue {
    static let folderName = "research-save-requests"
    static let defaultTimeout: TimeInterval = 10.0
    static let defaultPollInterval: TimeInterval = 0.05
    static let staleMaxAge: TimeInterval = 300.0

    static func defaultRequestsDirectory(
        isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active,
        fileManager: FileManager = .default
    ) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
        return AppInternalPaths.userDataDirectory(in: appSupport, isolation: isolation)
            .appending(path: folderName, directoryHint: .isDirectory)
    }

    // MARK: - Command side (submit & wait)

    static func submitAndWait(
        draft: ResearchDraft,
        figuresFolder: URL?,
        libraryRoot: URL,
        requestsDirectory: URL,
        timeout: TimeInterval = defaultTimeout,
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
            try? fileManager.removeItem(at: stagingURL)
        }
        do {
            try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
            if let figuresFolder {
                let targetFigures = stagingURL.appending(path: "figures", directoryHint: .isDirectory)
                try fileManager.copyItem(at: figuresFolder, to: targetFigures)
            }
            let request = ResearchSaveRequest(
                requestID: requestID,
                libraryRoot: LibraryWriteLease.canonicalPath(of: libraryRoot),
                createdAt: ISO8601DateFormatter().string(from: Date()),
                draft: draft,
                hasFigures: figuresFolder != nil
            )
            let encoder = ResearchTopicStore.makeEncoder()
            try encoder.encode(request).write(to: stagingURL.appending(path: "request.json"), options: .atomic)
            try fileManager.moveItem(at: stagingURL, to: pendingURL)
        } catch {
            try? fileManager.removeItem(at: stagingURL)
            throw error
        }

        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        while Date() < deadline {
            if let result = takeDoneResult(at: doneURL, fileManager: fileManager) {
                return result
            }
            Thread.sleep(forTimeInterval: pollInterval)
        }

        // Timed out: try to withdraw the pending folder atomically before giving up.
        do {
            try fileManager.moveItem(at: pendingURL, to: withdrawnURL)
            try? fileManager.removeItem(at: withdrawnURL)
            return ResearchSaveResult(
                state: "noAnswer",
                topicID: draft.topic.id,
                problems: ["SpinLab has this Library open but did not answer within \(Int(max(1, timeout.rounded())))s. Nothing was written."]
            )
        } catch {
            // Rename failed: the app claimed `pending-<id>` right at the deadline. Give it a brief grace window to finish writing `done-<id>.json`.
            if fileManager.fileExists(atPath: processingURL.path) {
                let graceDeadline = Date().addingTimeInterval(0.25)
                while Date() < graceDeadline {
                    if let result = takeDoneResult(at: doneURL, fileManager: fileManager) {
                        return result
                    }
                    Thread.sleep(forTimeInterval: min(0.02, pollInterval))
                }
            }
            if let result = takeDoneResult(at: doneURL, fileManager: fileManager) {
                return result
            }
            return ResearchSaveResult(
                state: "noAnswer",
                topicID: draft.topic.id,
                problems: ["SpinLab claimed the save request but did not finish before the timeout. Repeat the command to check or finish."]
            )
        }
    }

    private static func takeDoneResult(at doneURL: URL, fileManager: FileManager) -> ResearchSaveResult? {
        guard fileManager.fileExists(atPath: doneURL.path) else { return nil }
        defer { try? fileManager.removeItem(at: doneURL) }
        guard let data = try? Data(contentsOf: doneURL),
              let result = try? JSONDecoder().decode(ResearchSaveResult.self, from: data) else {
            return nil
        }
        return result
    }

    // MARK: - App side (claim, re-validate, save, respond)

    /// Processes at most one pending request whose target Library is currently held writable by `lease`.
    /// Returns `true` if a request was claimed and answered.
    @discardableResult
    static func processNext(
        requestsDirectory: URL,
        lease: LibraryWriteLease,
        assets: LibraryAssetService,
        fileManager: FileManager = .default
    ) -> Bool {
        guard fileManager.fileExists(atPath: requestsDirectory.path) else { return false }
        cleanupStale(in: requestsDirectory, fileManager: fileManager)

        guard let entries = try? fileManager.contentsOfDirectory(atPath: requestsDirectory.path) else {
            return false
        }
        for name in entries.sorted() where name.hasPrefix("pending-") {
            let requestID = String(name.dropFirst("pending-".count))
            guard !requestID.isEmpty else { continue }
            let pendingURL = requestsDirectory.appending(path: name, directoryHint: .isDirectory)
            guard let peekData = try? Data(contentsOf: pendingURL.appending(path: "request.json")),
                  let peek = try? JSONDecoder().decode(ResearchSaveRequest.self, from: peekData),
                  peek.schema == ResearchSaveRequest.schemaVersion else {
                continue
            }
            let targetRoot = URL(fileURLWithPath: peek.libraryRoot, isDirectory: true)
            guard lease.holdsWritableLease(for: targetRoot) else { continue }

            let processingURL = requestsDirectory.appending(path: "processing-\(requestID)", directoryHint: .isDirectory)
            do {
                try fileManager.moveItem(at: pendingURL, to: processingURL)
            } catch {
                // Withdrawn or claimed concurrently; never touch it.
                continue
            }
            defer { try? fileManager.removeItem(at: processingURL) }

            let result = executeClaimed(processingURL: processingURL, lease: lease, assets: assets, fileManager: fileManager)
            writeResponse(result, requestID: requestID, in: requestsDirectory, fileManager: fileManager)
            return true
        }
        return false
    }

    private static func executeClaimed(
        processingURL: URL,
        lease: LibraryWriteLease,
        assets: LibraryAssetService,
        fileManager: FileManager
    ) -> ResearchSaveResult {
        do {
            let requestData = try Data(contentsOf: processingURL.appending(path: "request.json"))
            let request = try JSONDecoder().decode(ResearchSaveRequest.self, from: requestData)
            guard request.schema == ResearchSaveRequest.schemaVersion else {
                return ResearchSaveResult(state: "refused", problems: ["Unsupported research save request schema."])
            }
            let targetRoot = URL(fileURLWithPath: request.libraryRoot, isDirectory: true)
            let figuresURL: URL? = request.hasFigures
                ? processingURL.appending(path: "figures", directoryHint: .isDirectory)
                : nil
            let service = ResearchTopicService(
                rootURL: targetRoot,
                assets: assets,
                lease: lease,
                writer: "app",
                fileManager: fileManager
            )
            return try service.save(draft: request.draft, figuresFolder: figuresURL)
        } catch {
            return ResearchSaveResult(state: "refused", problems: [error.localizedDescription])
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
            try data.write(to: tempURL, options: .atomic)
            if fileManager.fileExists(atPath: doneURL.path) {
                try? fileManager.removeItem(at: doneURL)
            }
            try fileManager.moveItem(at: tempURL, to: doneURL)
        } catch {
            try? fileManager.removeItem(at: tempURL)
        }
    }

    /// Background polling loop for `--inbox-agent topics save` requests while the app holds a Library writable (#666).
    static func runLoop(
        requestsDirectory: URL = defaultRequestsDirectory(),
        lease: LibraryWriteLease = .shared,
        pollInterval: Duration = .milliseconds(100)
    ) async {
        let assets = LibraryAssetService(libraryStore: LibraryStore())
        while !Task.isCancelled {
            while !Task.isCancelled && processNext(
                requestsDirectory: requestsDirectory,
                lease: lease,
                assets: assets
            ) {}
            try? await Task.sleep(for: pollInterval)
        }
    }

    static func cleanupStale(
        in requestsDirectory: URL,
        maxAge: TimeInterval = staleMaxAge,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: requestsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else { return }
        for url in entries {
            let name = url.lastPathComponent
            let isQueueEntry = name.hasPrefix(".staging-")
                || name.hasPrefix("pending-")
                || name.hasPrefix("processing-")
                || name.hasPrefix(".withdrawn-")
                || name.hasPrefix(".response-")
                || name.hasPrefix("done-")
            guard isQueueEntry else { continue }
            guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { continue }
            if now.timeIntervalSince(modified) > maxAge {
                try? fileManager.removeItem(at: url)
            }
        }
    }
}
