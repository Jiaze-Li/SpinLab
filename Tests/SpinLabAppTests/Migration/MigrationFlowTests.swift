import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
import SpinLabDomain

@Suite("WP8 migration flow")
struct MigrationFlowTests {
    typealias M = MigrationTestSupport

    @Test("full flow: preflight, build, reconcile, tombstone; source only gains the tombstone")
    func fullFlow() throws {
        let f = try M.makeFixture()
        defer { f.cleanup() }
        let before = try M.snapshot(f.source)
        let session = f.session()
        try session.freeze()
        let outcome = try session.preflight()
        #expect(outcome.unresolved.isEmpty)
        let result = try session.build()
        #expect(result.samples.count == 2)
        #expect(result.sources.count == 3)
        #expect(result.sources.filter { $0.sourceOnlyReason != nil }.count == 2)
        #expect(!FileManager.default.fileExists(atPath: MigrationMarkers.sentinelURL(f.target).path))
        #expect(LibraryLayoutRouter.resolve(rootURL: f.target).isV2)
        let tombstoned = try M.writeTombstone(f, after: session)
        var after = try M.snapshot(f.source)
        #expect(after.removeValue(forKey: "_spinlab/migrated_to.json") != nil)
        #expect(after == before)
        // the report holds the old-to-new mapping outside both libraries
        let report = MigrationReport.reportURL(directory: f.report, migrationID: tombstoned.migrationID)
        #expect(FileManager.default.fileExists(atPath: report.path))
    }

    @Test("the device comes from the sidecar or the original path, never the Library folder name")
    func deviceNotFromFolder() throws {
        let f = try M.makeFixture()
        defer { f.cleanup() }
        let scan = V1LibraryScanner().scan(rootURL: f.source)
        let afm = try #require(scan.samples.first { $0.uid == f.uidA }?.sources.first { $0.relativePath.hasSuffix("scan.ibw") })
        let context = V2LibraryBuilder.context(for: afm, disposition: nil, oldPath: "x")
        #expect(context.conditions[BuiltInConditionID.device]?.value == "device9")
        #expect(context.legacyPath == "/lab/device9/scan.ibw")
    }

    @Test("a second consecutive migration of the same source is refused")
    func secondMigrationRefused() throws {
        let f = try M.makeFixture()
        defer { f.cleanup() }
        let first = f.session()
        try first.freeze(); _ = try first.preflight(); try first.build(); try M.writeTombstone(f, after: first)
        let second = f.session()
        #expect(throws: MigrationError.self) { try second.freeze() }
    }
}
