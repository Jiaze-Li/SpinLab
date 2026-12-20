import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Test storage lifecycle")
struct TestStorageLifecycleTests {
    private let fm = FileManager.default
    private let now = Date()

    private func withBase(_ body: (URL) throws -> Void) throws {
        let base = fm.temporaryDirectory.appendingPathComponent("SL-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try body(base)
    }

    @discardableResult
    private func makeFolder(_ base: URL, pid: Int, entries: [String] = ["interaction_snapshot.json"], age: TimeInterval = 7200) throws -> URL {
        let dir = base.appendingPathComponent("com.spinlab.tests.\(pid)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for entry in entries {
            try Data("x".utf8).write(to: dir.appendingPathComponent(entry))
        }
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: dir.path)
        return dir
    }

    @Test("a dead process's old folder is reaped; live, young, own, unknown-content and look-alike folders are kept")
    func reapsOnlyProvenStaleFolders() throws {
        try withBase { base in
            let stale = try makeFolder(base, pid: 1001)
            let alive = try makeFolder(base, pid: 1002)
            let young = try makeFolder(base, pid: 1003, age: 60)
            let own = try makeFolder(base, pid: 1004)
            let foreign = try makeFolder(base, pid: 1005, entries: ["interaction_snapshot.json", "thesis.docx"])
            let lookAlike = base.appendingPathComponent("com.spinlab.tests.abc", isDirectory: true)
            try fm.createDirectory(at: lookAlike, withIntermediateDirectories: true)
            let real = base.appendingPathComponent("SpinLab", isDirectory: true)
            try fm.createDirectory(at: real, withIntermediateDirectories: true)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-99999)], ofItemAtPath: real.path)
            let target = base.appendingPathComponent("target", isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            let link = base.appendingPathComponent("com.spinlab.tests.1006")
            try fm.createSymbolicLink(at: link, withDestinationURL: target)

            let result = TestStorageLifecycle.reapStale(
                in: base, currentPID: 1004, now: now, isProcessAlive: { $0 == 1002 }
            )

            #expect(result.removed == ["com.spinlab.tests.1001"])
            #expect(!fm.fileExists(atPath: stale.path))
            for kept in [alive, young, own, foreign, lookAlike, real, target] {
                #expect(fm.fileExists(atPath: kept.path), "\(kept.lastPathComponent) must be kept")
            }
            #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil)
        }
    }

    @Test("producer names stay in sync with the cleanup inventory")
    func producerNamesAreReaped() throws {
        try withBase { base in
            let stale = try makeFolder(base, pid: 4001, entries: [
                ResearchFigureSeal.keyFileName, InboxAgentTrialStore.fileName
            ])
            let paths = AppInternalPaths(appSupportDirectoryURL: stale)
            for file in [paths.rulesBookSettingsURL, paths.ruleSetStateURL, paths.migrationStateURL, paths.migrationFailedURL] {
                try Data().write(to: file)
            }
            try fm.createDirectory(at: stale.appending(path: ResearchTopicSaveQueue.folderName), withIntermediateDirectories: false)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: stale.path)
            let result = TestStorageLifecycle.reapStale(in: base, currentPID: 1, now: now, isProcessAlive: { _ in false })
            #expect(result.removed == ["com.spinlab.tests.4001"])
            #expect(!fm.fileExists(atPath: stale.path))
        }
    }

    @Test("dry run reports without deleting")
    func dryRunDeletesNothing() throws {
        try withBase { base in
            let stale = try makeFolder(base, pid: 2001)
            let result = TestStorageLifecycle.reapStale(
                in: base, currentPID: 1, now: now, isProcessAlive: { _ in false }, dryRun: true
            )
            #expect(result.removed == ["com.spinlab.tests.2001"])
            #expect(fm.fileExists(atPath: stale.path))
        }
    }

    @Test("diagnostic-only folders: expired ones go, and only the newest fresh one is kept")
    func diagnosticLogsAreRetainedLonger() throws {
        try withBase { base in
            let logsOnly = try makeFolder(base, pid: 3001, entries: [], age: 7200)
            try fm.createDirectory(at: logsOnly.appendingPathComponent("logs"), withIntermediateDirectories: true)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: logsOnly.path)
            let tooOld = try makeFolder(base, pid: 3002, entries: [], age: 90000)
            try fm.createDirectory(at: tooOld.appendingPathComponent("logs"), withIntermediateDirectories: true)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-90000)], ofItemAtPath: tooOld.path)

            let newer = try makeFolder(base, pid: 3003, entries: [], age: 600)
            try fm.createDirectory(at: newer.appendingPathComponent("logs"), withIntermediateDirectories: true)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: newer.path)

            let result = TestStorageLifecycle.reapStale(
                in: base, currentPID: 1, now: now, isProcessAlive: { _ in false }
            )
            // Past retention goes; of the fresh diagnostic folders only the newest survives.
            #expect(result.removed == ["com.spinlab.tests.3001", "com.spinlab.tests.3002"])
            #expect(!fm.fileExists(atPath: logsOnly.path))
            #expect(fm.fileExists(atPath: newer.path))
        }
    }

    @Test("only strictly numeric pids are recognised")
    func parsesFolderNames() {
        #expect(TestStorageLifecycle.pid(fromFolderName: "com.spinlab.tests.123") == 123)
        #expect(TestStorageLifecycle.pid(fromFolderName: "com.spinlab.tests.") == nil)
        #expect(TestStorageLifecycle.pid(fromFolderName: "com.spinlab.tests.1/../x") == nil)
        #expect(TestStorageLifecycle.pid(fromFolderName: "SpinLab") == nil)
    }

    @Test("a folder of a live test process is never reaped, however old it is")
    func longRunningProcessFolderIsKept() throws {
        try withBase { base in
            let monthOld = try makeFolder(base, pid: 4001, age: 30 * 24 * 3600)
            let logsOnlyMonthOld = try makeFolder(base, pid: 4002, entries: [], age: 30 * 24 * 3600)
            try fm.createDirectory(at: logsOnlyMonthOld.appendingPathComponent("logs"), withIntermediateDirectories: true)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-30 * 24 * 3600)], ofItemAtPath: logsOnlyMonthOld.path)

            let result = TestStorageLifecycle.reapStale(
                in: base, currentPID: 1, now: now, isProcessAlive: { _ in true }
            )
            #expect(result.removed.isEmpty)
            #expect(fm.fileExists(atPath: monthOld.path))
            #expect(fm.fileExists(atPath: logsOnlyMonthOld.path))
        }
    }

    @Test("every base this process used is cleaned at exit; other pids and unknown content are untouched")
    func exitCleansAllBases() throws {
        try withBase { baseA in
            try withBase { baseB in
                let own = Int(ProcessInfo.processInfo.processIdentifier)
                let a = try makeFolder(baseA, pid: own, entries: ["pending_imports.json", "projects.json"])
                let b = try makeFolder(baseB, pid: own, entries: ["interaction_snapshot.json"])
                let otherPID = try makeFolder(baseA, pid: own + 1)
                let bystander = baseA.appendingPathComponent("SpinLab", isDirectory: true) // look-alike of the real folder
                try fm.createDirectory(at: bystander, withIntermediateDirectories: true)
                let withError = try makeFolder(baseB.appendingPathComponent("nested", isDirectory: true), pid: own, entries: [])
                try fm.createDirectory(at: withError.appendingPathComponent("logs"), withIntermediateDirectories: true)
                try Data("{\"level\":\"error\"}".utf8).write(to: withError.appendingPathComponent("logs/app_events.log"))
                try Data("x".utf8).write(to: withError.appendingPathComponent("projects.json"))
                let foreignContent = try makeFolder(baseA.appendingPathComponent("other", isDirectory: true), pid: own, entries: ["thesis.docx"])

                TestStorageLifecycle.cleanUpOwnFolders(in: [
                    baseA, baseB, baseB.appendingPathComponent("nested"), baseA.appendingPathComponent("other")
                ])

                #expect(!fm.fileExists(atPath: a.path))
                #expect(!fm.fileExists(atPath: b.path))
                #expect(fm.fileExists(atPath: otherPID.path))
                #expect(fm.fileExists(atPath: bystander.path))
                #expect(fm.fileExists(atPath: foreignContent.path))
                // A run that logged an error keeps only its logs.
                #expect(fm.fileExists(atPath: withError.appendingPathComponent("logs/app_events.log").path))
                #expect(!fm.fileExists(atPath: withError.appendingPathComponent("projects.json").path))
            }
        }
    }

    @Test("producer artifacts are protected during use and removed on exit or recovery")
    func producerLifecycle() throws {
        try withBase { base in
            let pid = Int(getpid())
            let own = try makeFolder(base, pid: pid, entries: [])
            let store = LibrarySettingsStore(settingsURL: own.appending(path: AppInternalPaths.settingsName))
            try store.save(.default)
            try store.save(.default)
            #expect(fm.fileExists(atPath: own.appending(path: "library_settings.json.backup").path))
            let lease = LibraryWriteLease(lockDirectory: own.appending(path: AppInternalPaths.locksName))
            try #require(lease.acquire(rootURL: base) == .writable)
            defer { lease.release() }
            TestStorageLifecycle.cleanUpOwnFolders(in: [base])
            #expect(fm.fileExists(atPath: store.settingsURL.path))
            func reap() -> [String] {
                TestStorageLifecycle.reapStale(in: base, currentPID: -1,
                    now: now.addingTimeInterval(7200), isProcessAlive: { _ in false }).removed
            }
            #expect(reap().isEmpty)
            let crashed = base.appending(path: "copy")
            try fm.copyItem(at: own, to: crashed)
            lease.release()
            TestStorageLifecycle.cleanUpOwnFolders(in: [base])
            #expect(!fm.fileExists(atPath: own.path))
            // A crash leaves the holder text but releases the kernel lock.
            try fm.moveItem(at: crashed, to: own)
            #expect(reap() == [own.lastPathComponent])
            #expect(reap().isEmpty)
            #expect(try fm.contentsOfDirectory(atPath: base.path).isEmpty)
        }
    }

    @Test("unrecognized lock and backup shapes, links and replacements are preserved")
    func ambiguousArtifacts() throws {
        try withBase { base in
            let target = base.appending(path: "external")
            try Data("private".utf8).write(to: target)
            let own = try makeFolder(base, pid: 8001, entries: [])
            let locks = own.appending(path: "locks")
            try fm.createDirectory(at: locks, withIntermediateDirectories: false)
            let lock = locks.appending(path: "library-" + String(repeating: "a", count: 32) + ".lock")
            func checkKept() {
                let result = TestStorageLifecycle.reapStale(in: base, currentPID: 1,
                    now: now.addingTimeInterval(7200), isProcessAlive: { _ in false })
                #expect(result.kept == [own.lastPathComponent])
            }
            try fm.createSymbolicLink(at: lock, withDestinationURL: target)
            checkKept()
            try fm.removeItem(at: lock)
            try Data("app 8002\n".utf8).write(to: lock)
            checkKept()
            try Data().write(to: lock)
            let unknown = locks.appending(path: "unknown")
            try Data().write(to: unknown)
            checkKept()
            try fm.removeItem(at: unknown)
            let settings = LibrarySettingsStore(settingsURL: own.appending(path: "library_settings.json"))
            try settings.save(.default)
            let backup = own.appending(path: "library_settings.json.backup")
            try fm.linkItem(at: target, to: backup)
            checkKept()
            try fm.removeItem(at: backup)
            try Data("unknown".utf8).write(to: backup)
            checkKept()
            try fm.removeItem(at: backup)
            var calls = 0
            let result = TestStorageLifecycle.reapStale(in: base, currentPID: 1,
                now: now.addingTimeInterval(7200), isProcessAlive: { _ in
                    calls += 1
                    if calls == 2 {
                        try? fm.moveItem(at: own, to: base.appending(path: "old"))
                        try? fm.createDirectory(at: own, withIntermediateDirectories: false)
                    }
                    return false
                })
            #expect(result.removed.isEmpty)
            #expect(fm.fileExists(atPath: own.path))
            #expect(try Data(contentsOf: target) == Data("private".utf8))
        }
    }

    @Test("all live processes are protected, including non-test executables")
    func processLivenessDecision() throws {
        #expect(TestStorageLifecycle.processIsAlive(ProcessInfo.processInfo.processIdentifier))
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let childPID = child.processIdentifier
        #expect(TestStorageLifecycle.processIsAlive(childPID))
        child.terminate()
        child.waitUntilExit()
        #expect(!TestStorageLifecycle.processIsAlive(childPID))
    }
}
