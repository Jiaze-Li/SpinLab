import Darwin
import Foundation
import SpinLabCore

/// One web library publish: rebuild the derived Growth projection the export reads, run the bundled publish
/// script, and record what came of it. The app's publish entry (`PublishFeatureStore.publishWebLibrary`) and the
/// background run both use it, so the page is built, checked and held the same way whichever of them publishes.
///
/// Only one publish runs on this Mac at a time: a second one waits for the first (it may have read the
/// Library before the newest change, so the second still runs).
enum WebLibraryPublishRun {
    /// How long a publish waits for another one before it gives up.
    static let waitForOtherPublish: Duration = .seconds(600)

    static func run(
        publisher: any WebLibraryPublishingCapability,
        publishRootURL: URL,
        libraryRootURL: URL,
        webRepoURL: URL,
        approvedRemovals: String? = nil,
        stateURL: URL? = nil,
        now: () -> Date = Date.init,
        lockDirectory: URL = LibraryWriteLease.defaultLockDirectory(),
        onOutput: @escaping @Sendable (_ kind: WebLibraryPublishOutputKind, _ line: String) -> Void
    ) async throws -> PublishOutcome {
        let lock = try await PublishLock.acquire(in: lockDirectory, timeout: waitForOtherPublish)
        defer { lock.release() }
        // Taken before anything is read: a change made while this publish runs gives another stamp, so it is published next.
        let stamp = try? WebLibraryChangeStamp.current(libraryRoot: libraryRootURL)
        let outcome: PublishOutcome
        if let problem = writeGrowthProjection(libraryRootURL: libraryRootURL) {
            outcome = .failed(stage: .export, summary: problem)
        } else {
            let lines = LineCollector()
            let exitCode = try await publisher.publishWebLibrary(
                publishRootURL: publishRootURL, libraryRootURL: libraryRootURL, webRepoURL: webRepoURL, approvedRemovals: approvedRemovals
            ) { kind, line in
                lines.append(.init(kind: kind, line: line))
                onOutput(kind, line)
            }
            outcome = PublishOutcomeResolver.resolve(exitCode: exitCode, outputLines: lines.all)
        }
        record(outcome, stamp: stamp, libraryRoot: libraryRootURL, webRepo: webRepoURL, in: stateStore(at: stateURL), now: now())
        return outcome
    }

    /// The update of this Library that waits for a person, if there is one.
    static func waitingHold(libraryRoot: URL, webRepo: URL, stateURL: URL? = nil) -> WebPublishHold? {
        stateStore(at: stateURL).load(libraryRoot: libraryRoot, webRepo: webRepo).hold
    }

    /// The record shared by the app and the background run, or the one at `url` in a test.
    private static func stateStore(at url: URL?) -> WebPublishStateStore {
        url.map { WebPublishStateStore(url: $0) } ?? WebPublishStateStore()
    }

    /// Says why the projection could not be written, nil when it was. V2 only; never a second authority.
    private static func writeGrowthProjection(libraryRootURL: URL) -> String? {
        do {
            try GrowthProjection.write(rootURL: libraryRootURL, store: LibraryStore(), rules: GrowthRulesSource.current().get(),
                                       labOptions: NewSampleFields.labOptions(), materialOptions: NewSampleFields.growthMaterialOptions())
            return nil
        } catch {
            return "The Growth records could not be prepared: \(error.localizedDescription)"
        }
    }

    private static func record(
        _ outcome: PublishOutcome, stamp: String?, libraryRoot: URL, webRepo: URL, in store: WebPublishStateStore, now: Date
    ) {
        var state = store.load(libraryRoot: libraryRoot, webRepo: webRepo)
        if var hold = WebPublishHold(outcome: outcome, stamp: stamp ?? "", now: now) {
            if let earlier = state.hold, earlier.isSameProblem(as: hold) {
                hold.heldAt = earlier.heldAt
                hold.notifiedAt = earlier.notifiedAt
            }
            state.hold = hold
        } else if outcome == .pushedToRemote || outcome == .noChanges {
            state.publishedStamp = stamp
            state.publishedAt = now
            state.hold = nil
        } else {
            return
        }
        do {
            try store.save(state)
        } catch {
            // failure-handled: without the record the next background run publishes again, which changes nothing
            AppLogger.shared.warning(.library, "Web publish record not saved", metadata: ["error": error.localizedDescription])
        }
    }

    private final class LineCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [PublishOutputLine] = []
        func append(_ line: PublishOutputLine) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [PublishOutputLine] { lock.lock(); defer { lock.unlock() }; return lines }
    }

    /// An exclusive `flock` the OS releases when the process ends, so a crashed publish never blocks the next.
    struct PublishLock {
        let descriptor: Int32

        static func acquire(in directory: URL, timeout: Duration) async throws -> PublishLock {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let path = directory.appending(path: "web-library-publish.lock").path
            let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw AppError.state("Could not open the publish lock: \(String(cString: strerror(errno)))") }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                let code = errno
                guard code == EWOULDBLOCK || code == EAGAIN, clock.now < deadline else {
                    close(fd)
                    throw AppError.state(code == EWOULDBLOCK || code == EAGAIN
                        ? "Another web library publish is still running; try again when it ends."
                        : "Could not take the publish lock: \(String(cString: strerror(code)))")
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { close(fd); throw error }
            }
            return PublishLock(descriptor: fd)
        }

        func release() {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
    }
}
