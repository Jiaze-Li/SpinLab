import Foundation

/// Application Support paths for app-internal state (NOT user-editable rule files).
/// Rule JSON files live in the user-configured Rules Book directory (see RulesBookSettings).
package struct AppInternalPaths {
    package static let settingsName = "library_settings.json"
    package static let backupExtension = "backup"
    package static let locksName = "locks"
    package let appSupportDirectoryURL: URL

    package var ruleSetStateURL: URL {
        appSupportDirectoryURL.appendingPathComponent("rule_set_state.json")
    }

    package var rulesBookSettingsURL: URL {
        appSupportDirectoryURL.appendingPathComponent("rules_book.json")
    }

    package var migrationStateURL: URL {
        appSupportDirectoryURL.appendingPathComponent(".migration_state.json")
    }

    package var migrationFailedURL: URL {
        appSupportDirectoryURL.appendingPathComponent(".migration_failed.json")
    }

    package init(fileManager: FileManager = .default) {
        // Isolated test launch: every internal file lives in the isolated config
        // directory. No production Application Support location is consulted.
        if let isolation = IsolatedLaunch.active {
            appSupportDirectoryURL = isolation.configDirectory
            return
        }
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)

        let bundleID = Bundle.main.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isMainApp = bundleID?.caseInsensitiveCompare("com.spinlab.app") == .orderedSame
        let appFolder: String
        if AppInternalPaths.isRunningTests() {
            TestStorageLifecycle.start(in: base)
            appFolder = TestStorageLifecycle.ownFolderName
        } else if isMainApp {
            appFolder = "SpinLab"
        } else if let bundleID, !bundleID.isEmpty {
            appFolder = bundleID
        } else {
            TestStorageLifecycle.start(in: base)
            appFolder = TestStorageLifecycle.ownFolderName
        }
        appSupportDirectoryURL = base.appendingPathComponent(appFolder, isDirectory: true)
    }

    package init(appSupportDirectoryURL: URL) {
        self.appSupportDirectoryURL = appSupportDirectoryURL
    }

    /// True while this process runs the test suite (XCTest or Swift Testing).
    package static func isRunningTests() -> Bool {
        let process = ProcessInfo.processInfo
        let env = process.environment
        return env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || env["XCTestSessionIdentifier"] != nil
            || Bundle.main.bundleURL.pathExtension.caseInsensitiveCompare("xctest") == .orderedSame
            || Bundle.main.bundlePath.localizedCaseInsensitiveContains(".xctest/")
            // `swift test` with Swift Testing runs inside swiftpm-testing-helper, whose main
            // bundle is not the .xctest bundle and which sets no XCTest environment variable.
            || process.arguments.contains("--test-bundle-path")
            || process.arguments.contains("-XCTest")
            || process.processName == "swiftpm-testing-helper"
            // `swift test` runs XCTest cases in the `xctest` host, whose main bundle is the tool
            // and which may set no XCTest environment variable (#409).
            || process.processName == "xctest"
    }

    /// The per-user SpinLab data folder (`pending_imports.json`, `interaction_snapshot.json`,
    /// `logs/`, `library_settings.json`, registry, ...) for code that defaults to the real
    /// location. It is `<appSupport>/SpinLab` in the real app; while tests run it is a
    /// per-process folder instead, so a test that builds a default-configured store or logger
    /// can never read or overwrite the real user's data. Explicitly injected paths must bypass this.
    package static func userDataDirectory(
        in appSupportURL: URL,
        isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active
    ) -> URL {
        if let isolation {
            return isolation.configDirectory
        }
        let folder: String
        if AppInternalPaths.isRunningTests() {
            TestStorageLifecycle.start(in: appSupportURL)
            folder = TestStorageLifecycle.ownFolderName
        } else {
            folder = "SpinLab"
        }
        return appSupportURL.appending(path: folder, directoryHint: .isDirectory)
    }
}

/// Lifecycle of the per-process `com.spinlab.tests.<pid>` folders that test runs create under
/// Application Support. Active only while tests run (it is started from the test-only branches
/// above): a test process (1) discards any leftover folder carrying its own pid, (2) reaps
/// folders orphaned by crashed or killed runs, and (3) deletes its own folder when it exits.
/// The folder is only ever removed when its name, owner, age, owning process and contents all
/// prove it is a stale test artifact; anything else is left alone.
package enum TestStorageLifecycle {
    package static let folderPrefix = "com.spinlab.tests."
    /// Orphaned folders younger than this are left alone (a dead pid may still be mid-teardown).
    package static let staleAge: TimeInterval = 3600
    /// Folders kept only for their diagnostic logs live longer.
    package static let diagnosticRetention: TimeInterval = 24 * 3600

    private static let knownEntries: Set<String> = [
        "rule_set_state.json", "rules_book.json", ".migration_state.json", ".migration_failed.json",
        "projects.json", "pending_imports.json", "archived_records.json",
        "interaction_snapshot.json", "inbox_agent_trial.json", "library_warnings.log",
        "research-figure-seal.key", ".DS_Store"
    ]

    package static var ownFolderName: String {
        folderPrefix + String(ProcessInfo.processInfo.processIdentifier)
    }

    private static var startedBases: [URL] = []
    private static var exitHookInstalled = false
    private static let startLock = NSLock()

    package static func start(in base: URL) {
        startLock.lock()
        defer { startLock.unlock() }
        guard !startedBases.contains(base) else { return }
        startedBases.append(base)
        let fm = FileManager.default
        let pid = ProcessInfo.processInfo.processIdentifier
        // Anything already under this pid's name predates this process (pid reuse): discard it.
        _ = ScratchFolder(base.appending(path: ownFolderName), fm)?.remove()
        reapStale(in: base, currentPID: pid)
        if !exitHookInstalled {
            exitHookInstalled = true
            atexit { TestStorageLifecycle.cleanUpOwnFoldersAtExit() }
        }
    }

    private static func cleanUpOwnFoldersAtExit() {
        cleanUpOwnFolders(in: startedBases)
    }

    package static func cleanUpOwnFolders(in bases: [URL]) {
        for base in bases { cleanUpOwnFolder(in: base) }
    }

    private static func cleanUpOwnFolder(in base: URL) {
        let fm = FileManager.default
        let own = base.appendingPathComponent(ownFolderName, isDirectory: true)
        _ = ScratchFolder(own, fm)?.remove(retainingErrors: true)
    }

    /// Removes folders left by dead test processes. Returns the removed and the kept names.
    @discardableResult
    package static func reapStale(
        in base: URL,
        currentPID: Int32,
        now: Date = Date(),
        isProcessAlive: (Int32) -> Bool = processIsAlive,
        dryRun: Bool = false,
        fileManager fm: FileManager = .default
    ) -> (removed: [String], kept: [String]) {
        var removed: [String] = []
        var kept: [String] = []
        let names = (try? fm.contentsOfDirectory(atPath: base.path)) ?? []
        var diagnostics: [(name: String, modified: Date, inode: ino_t)] = []
        for name in names.sorted() where name.hasPrefix(folderPrefix) {
            let url = base.appendingPathComponent(name, isDirectory: true)
            guard let pid = pid(fromFolderName: name), pid != currentPID, !isProcessAlive(pid),
                  let folder = ScratchFolder(url, fm),
                  let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            else { kept.append(name); continue }
            let logsOnly = (try? fm.contentsOfDirectory(atPath: url.path)) == ["logs"]
            let minAge = logsOnly ? diagnosticRetention : staleAge
            if logsOnly, now.timeIntervalSince(modified) < minAge {
                diagnostics.append((name, modified, folder.inode))
                continue
            }
            guard now.timeIntervalSince(modified) >= minAge else { kept.append(name); continue }
            guard !isProcessAlive(pid), dryRun || folder.remove() else { kept.append(name); continue }
            removed.append(name)
        }
        // Diagnostics: keep only the most recent log-only folder so runs do not accumulate.
        let newest = diagnostics.max { $0.modified < $1.modified }?.name
        for (name, modified, inode) in diagnostics {
            if name == newest { kept.append(name); continue }
            let url = base.appending(path: name)
            guard let pid = pid(fromFolderName: name), !isProcessAlive(pid),
                  let folder = ScratchFolder(url, fm), folder.inode == inode,
                  (try? fm.contentsOfDirectory(atPath: url.path)) == ["logs"],
                  (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date == modified,
                  dryRun || folder.remove() else { kept.append(name); continue }
            removed.append(name)
        }
        return (removed.sorted(), kept.sorted())
    }

    package static func pid(fromFolderName name: String) -> Int32? {
        guard name.hasPrefix(folderPrefix) else { return nil }
        let digits = name.dropFirst(folderPrefix.count)
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        guard let pid = Int32(digits), pid > 0, String(pid) == digits else { return nil }
        return pid
    }

    /// Even a reused pid may belong to a concurrent user. Only ESRCH proves absence.
    package static func processIsAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno != ESRCH
    }

    /// Pin and lock every entry through removal. Never recursively delete a path:
    /// new children make rmdir fail, and replaced names fail the identity check.
    private final class ScratchFolder {
        struct Entry {
            let parent: Int32
            let name: String
            let fd: Int32
            let info: stat
            let isDirectory: Bool
            let inLogs: Bool

            func unchanged(checkTime: Bool = true) -> Bool {
                var current = stat()
                return fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
                    && current.st_dev == info.st_dev && current.st_ino == info.st_ino
                    && (!checkTime || (current.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec
                        && current.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec))
                    && current.st_uid == getuid() && (isDirectory || current.st_nlink == 1)
            }

            func read(limit: Int) -> Data? {
                guard info.st_size <= limit else { return nil }
                var bytes = [UInt8](repeating: 0, count: Int(info.st_size) + 1)
                guard pread(fd, &bytes, bytes.count, 0) == info.st_size else { return nil }
                return Data(bytes.dropLast())
            }
        }

        private let base: Int32
        private var entries: [Entry] = []
        private var hasErrors = false
        var inode: ino_t { entries[0].info.st_ino }

        deinit {
            for entry in entries { close(entry.fd) }
            if base >= 0 { close(base) }
        }

        init?(_ url: URL, _ fm: FileManager) {
            base = open(url.deletingLastPathComponent().path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard base >= 0, let pid = pid(fromFolderName: url.lastPathComponent),
                  let root = pin(base, url.lastPathComponent, directory: true),
                  let names = try? fm.contentsOfDirectory(atPath: url.path) else { return nil }
            let settings = AppInternalPaths.settingsName
            let backup = settings + "." + AppInternalPaths.backupExtension
            for name in names {
                switch name {
                case "logs", AppInternalPaths.locksName, "registry", "config", "research-save-requests":
                    let logs = name == "logs"
                    guard let dir = pin(root.fd, name, directory: true, logs: logs),
                          let children = try? fm.contentsOfDirectory(atPath: url.appending(path: name).path)
                    else { return nil }
                    for child in children {
                        if logs {
                            guard ["app_events.log", "app_events.log.1", "import_audit.log"].contains(child)
                                || child.wholeMatch(of: #/import_audit\.log\.[0-9]+/#) != nil,
                                  let file = pin(dir.fd, child, logs: true) else { return nil }
                            if child == "app_events.log" {
                                guard let data = file.read(limit: 16 << 20) else { return nil }
                                hasErrors = data.range(of: Data(#""level":"error""#.utf8)) != nil
                            }
                        } else {
                            guard name == AppInternalPaths.locksName,
                                  child.wholeMatch(of: #/library-[0-9a-f]{32}\.lock/#) != nil,
                                  let file = pin(dir.fd, child), let data = file.read(limit: 64),
                                  data.isEmpty || [LibraryWriteLease.Holder.app, .background].contains(where: {
                                      data == Data("\($0.rawValue) \(pid)\n".utf8)
                                  }) else { return nil }
                        }
                    }
                case settings, backup:
                    guard names.contains(settings), let file = pin(root.fd, name),
                          let data = file.read(limit: 4 << 20),
                          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          object["allowedBatchPrefixes"] is [String],
                          object.keys.allSatisfy(Self.settingsKeys.contains) else { return nil }
                default:
                    guard knownEntries.contains(name), pin(root.fd, name) != nil else { return nil }
                }
            }
        }

        private static let settingsKeys: Set<String> = [
            "rootPath", "rootBookmarkData", "registryInternalPath", "registrySourcePath", "backupPath",
            "backupLastSyncedAt", "allowedBatchPrefixes", "lastRefreshAt", "obsidianExperimentVaultPath",
            "webLibraryRepoPath", "archiveRootsByPrefix"
        ]

        private func pin(_ parent: Int32, _ name: String, directory: Bool = false, logs: Bool = false) -> Entry? {
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_uid == getuid(), info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
                  directory || info.st_nlink == 1 else { return nil }
            let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var opened = stat()
            guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
                  flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
            let entry = Entry(parent: parent, name: name, fd: fd, info: opened, isDirectory: directory, inLogs: logs)
            entries.append(entry)
            return entry
        }

        func remove(retainingErrors: Bool = false) -> Bool {
            guard entries.allSatisfy({ $0.unchanged() }) else { return false }
            for entry in entries.reversed() {
                if retainingErrors && hasErrors && (entry.inLogs || entry.parent == base) { continue }
                guard entry.unchanged(checkTime: !entry.isDirectory),
                      unlinkat(entry.parent, entry.name, entry.isDirectory ? AT_REMOVEDIR : 0) == 0
                else { return false }
            }
            return true
        }
    }
}
