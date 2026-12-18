import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("WP8 fault injection and rerun")
struct MigrationFaultTests {
    typealias M = MigrationTestSupport
    struct Crash: Error {}

    private func crashing(_ f: M.Fixture, at point: MigrationFaultPoint) throws -> MigrationSession {
        let session = f.session()
        session.faultHook = { if $0 == point { throw Crash() } }
        try session.freeze()
        _ = try session.preflight()
        return session
    }

    /// What a finished copy must look like whichever way it got there.
    private func outcome(_ f: M.Fixture, _ result: MigrationBuildResult) -> [String] {
        result.sources.map { "\($0.oldPath)|\($0.sha256)|\($0.sourceOnlyReason == nil ? "std" : "src")|\($0.datasetIDs.count)" }.sorted()
    }

    private func cleanRun() throws -> [String] {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let session = f.session(); defer { session.abandon() }
        try session.freeze(); _ = try session.preflight()
        return outcome(f, try session.build())
    }

    static let pointsBeforeHandover: [MigrationFaultPoint] = [
        .afterSentinel, .afterDirectories, .afterMarker, .beforeSource(0), .afterSource(0), .beforeSource(1), .afterSource(2),
        .beforeReconcile, .afterReconcile, .beforeSentinelRemoval
    ]

    @Test("a crash at every build step leaves the source untouched, a copy nobody can open for writing, and a rerun converges", arguments: pointsBeforeHandover)
    func crashThenRerun(point: MigrationFaultPoint) throws {
        let expected = try cleanRun()
        let f = try M.makeFixture(); defer { f.cleanup() }
        let before = try M.snapshot(f.source)
        let first = try crashing(f, at: point)
        #expect(throws: Crash.self) { try first.build() }
        first.abandon()
        #expect(try M.snapshot(f.source) == before)
        #expect(LibraryMigrationGuard.blockReason(rootURL: f.target) != nil)
        let lease = LibraryWriteLease(lockDirectory: f.base.appending(path: "app-leases"))
        if case .readOnly = LibraryMigrationGuard.acquire(lease, rootURL: f.target) {} else { Issue.record("a half-built copy was writable") }
        lease.release()

        let second = f.session(); defer { second.abandon() }
        try second.freeze(); _ = try second.preflight()
        let result = try second.build()
        #expect(outcome(f, result) == expected)
        #expect(LibraryMigrationGuard.blockReason(rootURL: f.target) == nil)
        #expect(try M.snapshot(f.source) == before)
    }

    @Test("a crash while wiping an unfinished copy still converges on the next run")
    func crashWhileWiping() throws {
        let expected = try cleanRun()
        let f = try M.makeFixture(); defer { f.cleanup() }
        let first = try crashing(f, at: .afterSource(0))
        #expect(throws: Crash.self) { try first.build() }
        first.abandon()
        let second = try crashing(f, at: .duringWipe)
        #expect(throws: Crash.self) { try second.build() }
        second.abandon()
        let third = f.session(); defer { third.abandon() }
        try third.freeze(); _ = try third.preflight()
        #expect(outcome(f, try third.build()) == expected)
    }

    @Test("a crash after the copy is complete but before the tombstone: the rerun writes the tombstone")
    func crashBeforeTombstone() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let first = f.session()
        try first.freeze(); _ = try first.preflight(); try first.build()
        #expect(throws: Crash.self) { try M.writeTombstone(f, after: first, hook: { if $0 == .beforeTombstone { throw Crash() } }) }
        #expect(!FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path))
        let rerun = f.session(); defer { rerun.abandon() }
        try rerun.freeze()
        try rerun.completeInterruptedHandover()
        #expect(FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path))
    }

    @Test("a source that changed after the copy was made is not tombstoned")
    func changedSourceRefused() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let first = f.session()
        try first.freeze(); _ = try first.preflight(); try first.build()
        #expect(throws: Crash.self) { try M.writeTombstone(f, after: first, hook: { if $0 == .beforeTombstone { throw Crash() } }) }
        try Data("changed".utf8).write(to: f.source.appending(path: "batches/PN/PN501/samples/PN501-A/measurements/ahe/run.dat"))
        let rerun = f.session(); defer { rerun.abandon() }
        try rerun.freeze()
        #expect(throws: MigrationError.self) { try rerun.completeInterruptedHandover() }
        #expect(!FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path))
    }

    @Test("a crash right after the tombstone: the source is migrated and a second run is refused")
    func crashAfterTombstone() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let first = f.session()
        try first.freeze(); _ = try first.preflight(); try first.build()
        #expect(throws: Crash.self) { try M.writeTombstone(f, after: first, hook: { if $0 == .afterTombstone { throw Crash() } }) }
        let rerun = f.session()
        #expect(throws: MigrationError.self) { try rerun.freeze() }
    }

    @Test("a crash right after the sentinel is removed: the copy is complete, a new build leaves it alone, and the tombstone step finishes the run")
    func crashAfterSentinelRemoval() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let before = try M.snapshot(f.source)
        let first = try crashing(f, at: .afterSentinelRemoval)
        #expect(throws: Crash.self) { try first.build() }
        first.abandon()
        #expect(try M.snapshot(f.source) == before)
        // Removing the sentinel is the completion signal: the copy is a finished Library, not a half-built one.
        #expect(LibraryMigrationGuard.blockReason(rootURL: f.target) == nil)
        #expect(LibraryLayoutRouter.resolve(rootURL: f.target).isV2)
        let copy = try M.snapshot(f.target)

        let rebuild = f.session()
        try rebuild.freeze(); _ = try rebuild.preflight()
        #expect(throws: MigrationError.self) { try rebuild.build() }
        rebuild.abandon()
        #expect(try M.snapshot(f.target) == copy)

        let finish = f.session(); defer { finish.abandon() }
        try finish.freeze()
        try finish.completeInterruptedHandover()
        var after = try M.snapshot(f.source)
        #expect(after.removeValue(forKey: "_spinlab/migrated_to.json") != nil)
        #expect(after == before)
    }

    @Test(
        "a crash before or after the settings switch: the source is unchanged, a rerun of the switch converges, and rollback still restores the original settings",
        arguments: [MigrationFaultPoint.beforeSettingsSwitch, .afterSettingsSwitch]
    )
    func crashAroundSettingsSwitch(point: MigrationFaultPoint) throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let before = try M.snapshot(f.source)
        let session = f.session(); defer { session.abandon() }
        try session.freeze(); _ = try session.preflight(); try session.build()
        let store = LibrarySettingsStore(settingsURL: f.base.appending(path: "settings/library_settings.json"), isolation: nil)
        var original = LibrarySettings.default
        original.rootPath = f.source.path
        original.backupPath = f.base.appending(path: "backup-folder").path
        original.allowedBatchPrefixes = ["PN"]
        try store.save(original)

        #expect(throws: Crash.self) {
            try LibraryRootSwitch.apply(newRoot: f.target, reportDirectory: f.report, store: store, faultHook: { if $0 == point { throw Crash() } })
        }
        #expect(store.load().rootPath == (point == .beforeSettingsSwitch ? f.source.path : f.target.path))
        #expect(try M.snapshot(f.source) == before)
        #expect(LibraryMigrationGuard.blockReason(rootURL: f.target) == nil, "the copy was already complete")

        try LibraryRootSwitch.apply(newRoot: f.target, reportDirectory: f.report, store: store)
        #expect(store.load().rootPath == f.target.path)
        #expect(store.load().rootBookmarkData != nil)
        #expect(try LibraryRootSwitch.restore(reportDirectory: f.report, store: store))
        #expect(store.load() == original, "the rerun must not have recorded the switched settings as the ones to go back to")
    }

    @Test("a target that holds something else is never written into; accepting a finding lets the build through")
    func foreignTargetAndAcceptance() throws {
        let f = try M.makeFixture { f in
            try FileManager.default.createDirectory(at: f.target, withIntermediateDirectories: true)
            try Data("mine".utf8).write(to: f.target.appending(path: "notes.txt"))
        }
        defer { f.cleanup() }
        let session = f.session(); defer { session.abandon() }
        try session.freeze(); _ = try session.preflight()
        #expect(throws: MigrationError.self) { try session.build() }
        #expect(try Data(contentsOf: f.target.appending(path: "notes.txt")) == Data("mine".utf8))
        #expect(!FileManager.default.fileExists(atPath: MigrationMarkers.sentinelURL(f.target).path))

        let g = try M.makeFixture { g in
            let url = g.source.appending(path: "batches/PN/PN501/samples/PN501-A/sample.json")
            var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            object["legacySampleKey"] = "OTHER"
            try M.write(object, to: url)
        }
        defer { g.cleanup() }
        let probe = g.session(); defer { probe.abandon() }
        try probe.freeze()
        let ids = try probe.preflight().unresolved.map(\.id)
        probe.abandon()
        let accepted = g.session(accept: Set(ids)); defer { accepted.abandon() }
        try accepted.freeze(); _ = try accepted.preflight()
        #expect(try accepted.build().samples.count == 2)
    }
}
