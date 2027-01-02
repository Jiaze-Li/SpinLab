import CryptoKit
import Darwin
import Foundation

/// Process-lifetime write lease for the one Library this SpinLab process has open.
///
/// Only one local SpinLab process may write to a given Library (task 3). The lease is an
/// exclusive, non-blocking `flock` on a lock file that lives OUTSIDE the Library, keyed by the
/// canonical (symlink-resolved) Library path. The OS releases it when the process exits or
/// crashes, so there is no cleanup logic. This is not multi-user or multi-device coordination.
///
/// Fail-closed: if the lease cannot be taken for any reason, this process is read-only for that
/// Library. Writes inside a read-only Library are refused by `ensureWritable(_:)`, which the
/// persistence boundaries call before touching disk. Paths outside the current Library are
/// never affected.
package final class LibraryWriteLease: @unchecked Sendable {
    /// The lease the app uses. It is one per process; `testScoped` is only ever bound by tests.
    package static var shared: LibraryWriteLease { testScoped ?? process }

    /// Lets a test run against its own lease, so suites running in parallel (any test that builds
    /// app state re-acquires the process lease) cannot change it underneath the test.
    @TaskLocal package static var testScoped: LibraryWriteLease?

    private static let process = LibraryWriteLease()

    package enum State: Equatable {
        /// No Library has been opened by this process yet.
        case none
        case writable
        case readOnly(reason: String)
    }

    package static let readOnlyMessage = "这个 Library 已在另一个 SpinLab 中打开，当前为只读"

    /// Who holds the lease. The background phone collector holds it only for one short run, so the app
    /// waits for it to finish (`backgroundHolderWait`) instead of opening the Library read-only.
    package enum Holder: String {
        case app
        case background
    }

    /// How long `acquire` waits while the background collector holds the lease. The collector's runs are
    /// short; a longer hold (a slow photo download) leaves the app read-only as before.
    package var backgroundHolderWait: TimeInterval = 15
    /// Sleep used between wait retries in `acquire`; injectable so tests step deterministically.
    package var waitSleep: (useconds_t) -> Void = { _ = usleep($0) }

    private let lock = NSLock()
    /// Injectable for tests; nil resolves the per-user data directory.
    package var lockDirectory: URL?
    private var canonicalRootPath: String?
    private var lockDescriptor: Int32 = -1
    private var currentState: State = .none
    private var currentSessionID: String?

    /// `lockDirectory` is injectable for tests; nil resolves the per-user data directory.
    package init(lockDirectory: URL? = nil) {
        self.lockDirectory = lockDirectory
    }

    deinit {
        if lockDescriptor >= 0 { close(lockDescriptor) }
    }

    package var state: State {
        lock.lock(); defer { lock.unlock() }
        return currentState
    }

    /// Identity of the current open of a Library. Every `acquire` (including A→B→A) mints a new one and
    /// `release` clears it, so work captured under an earlier open can never pass for the current one.
    package var sessionID: String? {
        lock.lock(); defer { lock.unlock() }
        return currentSessionID
    }

    package var isReadOnly: Bool {
        if case .readOnly = state { return true }
        return false
    }

    /// Releases any previously held lease, then evaluates `rootURL`. Performs no write inside the
    /// Library and does not create the Library folder. Call before any Library write on open or
    /// when switching Library.
    @discardableResult
    package func acquire(rootURL: URL?, as holder: Holder = .app) -> State {
        lock.lock(); defer { lock.unlock() }
        releaseLocked()
        currentSessionID = rootURL == nil ? nil : UUID().uuidString.lowercased()
        guard let rootURL else {
            currentState = .none
            return currentState
        }
        let canonical = Self.canonicalPath(of: rootURL)
        canonicalRootPath = canonical
        let directory = lockDirectory ?? Self.defaultLockDirectory()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            currentState = .readOnly(reason: "Could not prepare the lock folder: \(error.localizedDescription)")
            return currentState
        }
        let lockPath = Self.lockPath(ofCanonical: canonical, in: directory)
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            currentState = .readOnly(reason: "Could not open the lock file: \(String(cString: strerror(errno)))")
            return currentState
        }
        var code: Int32 = 0
        let waitUntil = Date().addingTimeInterval(holder == .app ? backgroundHolderWait : 0)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            code = errno
            let busy = code == EWOULDBLOCK || code == EAGAIN
            guard busy, Self.mayRetryForBackground(fd), Date() < waitUntil else { break }
            waitSleep(200_000)
            code = 0
        }
        guard code == 0 else {
            close(fd)
            currentState = .readOnly(reason: code == EWOULDBLOCK || code == EAGAIN
                ? Self.readOnlyMessage
                : "Could not lock the Library: \(String(cString: strerror(code)))")
            return currentState
        }
        Self.recordHolder(holder, in: fd)
        lockDescriptor = fd
        currentState = .writable
        return currentState
    }

    private static func lockPath(ofCanonical path: String, in directory: URL) -> String {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "library-\(digest.prefix(32)).lock").path
    }

    /// Whether a running SpinLab has written itself into the lock file as the one that holds this Library. It only reads, so
    /// it can be asked before a long piece of work. The lock itself decides: text a crashed process left behind can name a
    /// process that is another program by now.
    package func appSeemsToHold(_ rootURL: URL) -> Bool {
        let path = Self.lockPath(ofCanonical: Self.canonicalPath(of: rootURL), in: lockDirectory ?? Self.defaultLockDirectory())
        guard let data = FileManager.default.contents(atPath: path) else { return false }
        let words = String(decoding: data.prefix(64), as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard words.count == 2, words[0] == Holder.app.rawValue, let pid = pid_t(words[1]), pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// The holder writes who it is into the lock file it locked; the lock itself, not the text, decides.
    private static func recordHolder(_ holder: Holder, in fd: Int32) {
        let text = "\(holder.rawValue) \(getpid())\n"
        _ = ftruncate(fd, 0)
        _ = text.withCString { pwrite(fd, $0, strlen($0), 0) }
    }

    /// True when the lock file names the background collector, or is temporarily empty during the
    /// holder's `ftruncate`-before-`LOCK_UN` (or post-`flock` pre-`recordHolder`) window.
    private static func mayRetryForBackground(_ fd: Int32) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 64)
        let count = pread(fd, &buffer, buffer.count, 0)
        guard count >= 0 else { return false }
        if count == 0 { return true }
        return String(decoding: buffer.prefix(count), as: UTF8.self).hasPrefix(Holder.background.rawValue + " ")
    }

    /// Keeps the Library this lease was just acquired for, but read-only for a reason that is not another
    /// process (a Library marked as an unfinished copy or as migrated away). Gives up the OS lock too, so the
    /// marker, not the lock, decides; there is no way back to writable except acquiring again.
    @discardableResult
    package func restrictToReadOnly(reason: String) -> State {
        lock.lock(); defer { lock.unlock() }
        releaseLocked()
        currentState = .readOnly(reason: reason)
        return currentState
    }

    package func release() {
        lock.lock(); defer { lock.unlock() }
        releaseLocked()
        canonicalRootPath = nil
        currentSessionID = nil
        currentState = .none
    }

    private func releaseLocked() {
        if lockDescriptor >= 0 {
            _ = ftruncate(lockDescriptor, 0)
            flock(lockDescriptor, LOCK_UN)
            close(lockDescriptor)
            lockDescriptor = -1
        }
    }

    /// True only when this lease currently holds the writable lock for exactly `rootURL`.
    /// Stricter than `ensureWritable`, which also passes when no lease exists at all.
    package func holdsWritableLease(for rootURL: URL) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard case .writable = currentState, let root = canonicalRootPath else { return false }
        return root == Self.canonicalPath(of: rootURL)
    }

    /// Throws when `url` lies inside the Library this process holds read-only.
    package func ensureWritable(_ url: URL) throws {
        let snapshot: (State, String?) = {
            lock.lock(); defer { lock.unlock() }
            return (currentState, canonicalRootPath)
        }()
        guard case let .readOnly(reason) = snapshot.0, let root = snapshot.1 else { return }
        let target = Self.canonicalPath(of: url)
        if target == root || target.hasPrefix(root + "/") {
            throw AppError.state(reason)
        }
    }

    /// Non-throwing form for Bool-returning writers.
    package func allowsWrite(to url: URL) -> Bool {
        (try? ensureWritable(url)) != nil
    }

    /// Symlink-resolved absolute path. Resolves the deepest existing ancestor so paths that do
    /// not exist yet still compare equal to their real location.
    package static func canonicalPath(of url: URL) -> String {
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in tail { resolved.append(path: component) }
        return resolved.path
    }

    package static func defaultLockDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
        return AppInternalPaths.userDataDirectory(in: appSupport).appending(path: AppInternalPaths.locksName, directoryHint: .isDirectory)
    }
}
