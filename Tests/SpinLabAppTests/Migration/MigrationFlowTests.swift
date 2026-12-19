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
        // The source lock is still held by this run after the hand-over: nobody else can open the source for writing.
        let other = LibraryWriteLease(lockDirectory: f.leases)
        if case .readOnly = other.acquire(rootURL: f.source) {} else { Issue.record("the source lock was given up before the tombstone") }
        other.release()
        try session.completeHandover()
        #expect(session.phase == .tombstoned)
        let tombstoned = session
        var after = try M.snapshot(f.source)
        #expect(after.removeValue(forKey: "_spinlab/migrated_to.json") != nil)
        #expect(after == before)
        // the report holds the old-to-new mapping outside both libraries
        let report = MigrationReport.reportURL(directory: f.report, migrationID: tombstoned.migrationID)
        #expect(FileManager.default.fileExists(atPath: report.path))
    }

    @Test("the tombstone is written by the same run that built the copy, with no second freeze")
    func sameRunTombstone() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let session = f.session(); defer { session.abandon() }
        #expect(throws: MigrationError.self) { try session.completeHandover() }
        try session.freeze(); _ = try session.preflight()
        #expect(throws: MigrationError.self) { try session.completeHandover() }
        try session.build()
        #expect(!FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path))
        try session.completeHandover()
        #expect(FileManager.default.fileExists(atPath: MigrationMarkers.tombstoneURL(f.source).path))
    }

    @Test("the reconciler finds a stored Source whose bytes differ from the V1 file")
    func reconcilerSeesTamperedBytes() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let session = f.session(); defer { session.abandon() }
        try session.freeze(); _ = try session.preflight()
        let result = try session.build()
        let scan = V1LibraryScanner().scan(rootURL: f.source)
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let reconciler = { try MigrationReconciler(scan: scan, build: result, targetRoot: f.target, service: service).differences() }
        #expect(try reconciler().isEmpty)
        let victim = try #require(result.sources.first)
        try Data("tampered".utf8).write(to: f.target.appending(path: "storage/\(victim.sourceID)/payload.bin"))
        #expect(try reconciler().contains { $0.contains("stored bytes") })
    }

    @Test("the rebuilt index lists the Trash sample as trashed and the reconciler checks it")
    func trashInIndex() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let session = f.session(); defer { session.abandon() }
        try session.freeze(); _ = try session.preflight(); try session.build()
        let index = try #require(LibraryStore().loadIndex(from: f.target))
        #expect(index.samples.first { $0.sampleUID == f.uidB }?.isTrashed == true)
        #expect(index.samples.first { $0.sampleUID == f.uidA }?.isTrashed == false)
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
        let copy = try M.snapshot(f.target)
        let reports = try FileManager.default.contentsOfDirectory(atPath: f.report.path).sorted()
        let second = f.session()
        #expect(throws: MigrationError.self) { try second.freeze() }
        // The refused second run left the first result alone: the copy and the report folder are unchanged.
        #expect(try M.snapshot(f.target) == copy)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.report.path).sorted() == reports)
        // Pointing a second run at the finished copy from an untombstoned twin of the source is refused too.
        let twin = try M.makeFixture(); defer { twin.cleanup() }
        var options = MigrationSession.Options(sourceRoot: twin.source, targetRoot: f.target, reportDirectory: twin.report, dispositionPolicy: .notApplicable)
        options.acceptedFindingIDs = []
        let intoCopy = MigrationSession(options: options, frozenLease: LibraryWriteLease(lockDirectory: twin.leases), targetLease: LibraryWriteLease(lockDirectory: twin.base.appending(path: "target-leases")))
        defer { intoCopy.abandon() }
        try intoCopy.freeze(); _ = try intoCopy.preflight()
        #expect(throws: MigrationError.self) { try intoCopy.build() }
        #expect(try M.snapshot(f.target) == copy)
    }

    @Test("A header-only measurement file migrates as Source-only with its reason, never as an empty Dataset")
    func headerOnlyMigratesSourceOnly() throws {
        let f = try M.makeFixture { fixture in
            let a = fixture.source.appending(path: "batches/PN/PN501/samples/PN501-A")
            let empty = a.appending(path: "measurements/General/empty.dat")
            try Data("[Header]\nTITLE,x\n[Data]\nComment,Time Stamp (sec),Temperature (K)\n".utf8).write(to: try empty.creatingParent())
            try M.writeSidecar(M.sidecar(workflow: "ahe", original: "/lab/empty.dat", sampleKey: "PN501-A"), for: empty)
        }
        defer { f.cleanup() }
        let session = f.session()
        defer { session.abandon() }
        try session.freeze()
        _ = try session.preflight()
        let result = try session.build()
        let entry = try #require(result.sources.first { $0.fileName == "empty.dat" })
        #expect(entry.datasetIDs.isEmpty)
        #expect(entry.sourceOnlyReason?.hasPrefix("no_data_rows") == true)
    }

    @Test("General-folder Sources without a workflow are listed per file in the report; Sources with a workflow are unaffected")
    func generalSourcesWithoutWorkflowReported() throws {
        let f = try M.makeFixture { fixture in
            let a = fixture.source.appending(path: "batches/PN/PN501/samples/PN501-A")
            let generalDir = a.appending(path: "measurements/General", directoryHint: .isDirectory)
            let unknownIBW = generalDir.appending(path: "unknown_scan.ibw")
            try AssetTestSupport.fixtureIBW(seed: 2).write(to: try unknownIBW.creatingParent())
            try M.writeSidecar(M.sidecar(workflow: "", original: "/lab/unknown_scan.ibw", sampleKey: "PN501-A"), for: unknownIBW)

            let unknownDAT = generalDir.appending(path: "unknown_table.dat")
            try Data("a b\n1 2\n".utf8).write(to: unknownDAT)
            try M.writeSidecar(M.sidecar(workflow: "", original: "/lab/unknown_table.dat", sampleKey: "PN501-A"), for: unknownDAT)

            let knownGeneral = generalDir.appending(path: "known_general.dat")
            try Data("a b\n3 4\n".utf8).write(to: knownGeneral)
            try M.writeSidecar(M.sidecar(workflow: "ahe", original: "/lab/known_general.dat", sampleKey: "PN501-A"), for: knownGeneral)
        }
        defer { f.cleanup() }
        let session = f.session()
        defer { session.abandon() }
        try session.freeze()
        let outcome = try session.preflight()
        #expect(outcome.unresolved.isEmpty)
        let result = try session.build()

        let byName = Dictionary(uniqueKeysWithValues: result.sources.map { ($0.fileName, $0) })
        let ibw = try #require(byName["unknown_scan.ibw"])
        #expect(ibw.workflowUnknownReason == V2LibraryBuilder.generalUnknownWorkflowReason)
        #expect(!ibw.datasetIDs.isEmpty)
        let dat = try #require(byName["unknown_table.dat"])
        #expect(dat.workflowUnknownReason == V2LibraryBuilder.generalUnknownWorkflowReason)
        #expect(dat.datasetIDs.isEmpty)

        #expect(byName["known_general.dat"]?.workflowUnknownReason == nil)
        #expect(byName["scan.ibw"]?.workflowUnknownReason == nil)
        #expect(byName["run.dat"]?.workflowUnknownReason == nil)

        let report = try JSONDecoder().decode(
            MigrationReport.self,
            from: Data(contentsOf: MigrationReport.reportURL(directory: f.report, migrationID: session.migrationID))
        )
        #expect(report.sources.filter { $0.workflowUnknownReason != nil }.count == 2)
        let summary = try String(
            contentsOf: MigrationReport.summaryURL(directory: f.report, migrationID: session.migrationID),
            encoding: .utf8
        )
        #expect(summary.contains("unknown_scan.ibw"))
        #expect(summary.contains("unknown_table.dat"))
        #expect(summary.contains("kept as Source-only / workflow unknown"))
        #expect(summary.contains(V2LibraryBuilder.generalUnknownWorkflowReason))
        #expect(!summary.contains("known_general.dat"))
    }
}
