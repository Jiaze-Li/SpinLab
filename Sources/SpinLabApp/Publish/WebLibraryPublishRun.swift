import Darwin
import Foundation
import SpinLabCore

/// One web library publish: rebuild the derived Growth projection the export reads, then run the bundled
/// publish script. The app's publish entry (`PublishFeatureStore.publishWebLibrary`) and the background
/// phone collector both run it, so the page is built the same way whichever of them publishes.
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
        lockDirectory: URL = LibraryWriteLease.defaultLockDirectory(),
        onOutput: @escaping @Sendable (_ kind: WebLibraryPublishOutputKind, _ line: String) -> Void
    ) async throws -> Int32 {
        let lock = try await PublishLock.acquire(in: lockDirectory, timeout: waitForOtherPublish)
        defer { lock.release() }
        // V2 only; never a second authority.
        try GrowthProjection.write(rootURL: libraryRootURL, store: LibraryStore(), rules: GrowthRulesSource.current().get(),
                                   labOptions: NewSampleFields.labOptions(), materialOptions: NewSampleFields.growthMaterialOptions())
        return try await publisher.publishWebLibrary(
            publishRootURL: publishRootURL, libraryRootURL: libraryRootURL, webRepoURL: webRepoURL, onOutput: onOutput
        )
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
