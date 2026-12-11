import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
import SpinLabDomain

/// Synthetic V1 Libraries for the WP8 suites. Temp folders only; never a real Library or Rules Book.
enum MigrationTestSupport {
    struct Fixture {
        let base: URL
        var source: URL { base.appending(path: "v1", directoryHint: .isDirectory) }
        var target: URL { base.appending(path: "v2", directoryHint: .isDirectory) }
        var report: URL { base.appending(path: "report", directoryHint: .isDirectory) }
        var leases: URL { base.appending(path: "leases", directoryHint: .isDirectory) }
        let uidA = "smp_" + "aaaaaaaa-0000-4000-8000-000000000001"
        let uidB = "smp_" + "bbbbbbbb-0000-4000-8000-000000000002"
        let ibwSha: String
        let datSha: String

        /// A lease of its own for whoever holds the copy (the app, or rollback checking that nobody does).
        func copyLease() -> LibraryWriteLease { LibraryWriteLease(lockDirectory: base.appending(path: "copy-leases")) }

        func cleanup() {
            let fm = FileManager.default
            _ = try? Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-R", "u+w", base.path]).waitUntilExit()
            try? fm.removeItem(at: base)
        }

        func session(
            accept: Set<String> = [], policy: DispositionListPolicy = .notApplicable, report overrideReport: URL? = nil
        ) -> MigrationSession {
            var options = MigrationSession.Options(
                sourceRoot: source, targetRoot: target, reportDirectory: overrideReport ?? report, dispositionPolicy: policy
            )
            options.acceptedFindingIDs = accept
            return MigrationSession(
                options: options, frozenLease: LibraryWriteLease(lockDirectory: leases),
                targetLease: LibraryWriteLease(lockDirectory: base.appending(path: "target-leases"))
            )
        }
    }

    /// The tombstone step as the tool runs it: a fresh process takes the source lock and marks it migrated.
    @discardableResult
    static func writeTombstone(_ f: Fixture, after built: MigrationSession, hook: ((MigrationFaultPoint) throws -> Void)? = nil) throws -> MigrationSession {
        built.abandon()
        let next = f.session()
        next.faultHook = hook
        try next.freeze()
        defer { next.abandon() }
        try next.completeInterruptedHandover()
        return next
    }

    static let iso = ISO8601DateFormatter()

    static func makeBase() throws -> URL {
        let base = FileManager.default.temporaryDirectory.appending(path: "SpinLab_WP8_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static func write(_ object: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: url)
    }

    static func sampleObject(key: String, uid: String?, batch: String, trashed: Bool = false, extra: [String: Any] = [:]) -> [String: Any] {
        var object: [String: Any] = [
            "id": key, "displayName": key, "batchId": batch, "substrateRaw": "Si", "substrateDisplay": "Si",
            "updatedAt": "2026-01-02T03:04:05Z", "legacySampleKey": key, "future_field": "kept"
        ]
        if let uid { object["sampleUID"] = uid }
        if trashed { object["deletedAt"] = "2026-06-01T00:00:00Z" }
        return object.merging(extra) { $1 }
    }

    static func batchObject(id: String, keys: [String], extra: [String: Any] = [:]) -> [String: Any] {
        ([
            "id": id, "displayName": id, "sheetName": "s", "metadata": [String: String](), "numericTags": [String: Double](),
            "numericDisplay": [String: String](), "sampleKeys": keys, "updatedAt": "2026-01-01T00:00:00Z"
        ] as [String: Any]).merging(extra) { $1 }
    }

    static func sidecar(workflow: String, original: String, sampleKey: String?, conditions: [String: String] = [:]) -> SpinLabFileSidecar {
        let fields = SidecarRuleFields(
            sampleID: nil,
            conditions: conditions.mapValues { SourcedValue(value: $0, source: RuleRef.migrationV1(fieldPath: "test")) },
            substrateTags: []
        )
        return SpinLabFileSidecar(
            workflow: workflow, workflowDisplayName: workflow, channels: [], sourceFilePath: original,
            appliedAt: Date(timeIntervalSince1970: 1_700_000_000),
            ruleSnapshot: SidecarRuleSnapshot(ruleSetVersion: 1, ruleSetFingerprint: "t", appliedAt: Date(timeIntervalSince1970: 1_700_000_000), fields: fields),
            sampleKey: sampleKey
        )
    }

    static func writeSidecar(_ sidecar: SpinLabFileSidecar, for file: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(sidecar).write(to: URL(fileURLWithPath: file.path + ".spinlab.json"))
    }

    /// Batch PN501 with sample A (an AFM file and a table file, device only in the original path) and a
    /// trashed sample B (one table file). Folder names deliberately carry a device that is NOT the right one.
    static func makeFixture(customize: (Fixture) throws -> Void = { _ in }) throws -> Fixture {
        let base = try makeBase()
        let ibw = AssetTestSupport.fixtureIBW(seed: 1)
        let dat = Data("x y\n1 2\n3 4\n".utf8)
        let fixture = Fixture(
            base: base, ibwSha: AssetHashing.sha256Hex(ibw), datSha: AssetHashing.sha256Hex(dat)
        )
        let root = fixture.source
        let batchDir = root.appending(path: "batches/PN/PN501", directoryHint: .isDirectory)
        try write(batchObject(id: "PN501", keys: ["PN501-A", "PN501-B"]), to: batchDir.appending(path: "batch.json"))
        let a = batchDir.appending(path: "samples/PN501-A")
        try write(sampleObject(key: "PN501-A", uid: fixture.uidA, batch: "PN501"), to: a.appending(path: "sample.json"))
        let afm = a.appending(path: "measurements/afm/scan.ibw")
        try FileManager.default.createDirectory(at: afm.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ibw.write(to: afm)
        try writeSidecar(sidecar(workflow: "afm", original: "/lab/device9/scan.ibw", sampleKey: "PN501-A"), for: afm)
        let table = a.appending(path: "measurements/ahe/run.dat")
        try FileManager.default.createDirectory(at: table.deletingLastPathComponent(), withIntermediateDirectories: true)
        try dat.write(to: table)
        try writeSidecar(sidecar(workflow: "ahe", original: "/lab/device2/run.dat", sampleKey: "PN501-A", conditions: ["temperature": "300 K"]), for: table)
        try Data("chart".utf8).write(to: a.appending(path: "plots/chart.png").creatingParent())
        let b = batchDir.appending(path: "samples/PN501-B")
        try write(sampleObject(key: "PN501-B", uid: fixture.uidB, batch: "PN501", trashed: true), to: b.appending(path: "sample.json"))
        let trashedFile = b.appending(path: "measurements/ahe/other.dat")
        try FileManager.default.createDirectory(at: trashedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("1 2\n".utf8).write(to: trashedFile)
        try writeSidecar(sidecar(workflow: "ahe", original: "/lab/other.dat", sampleKey: "PN501-B"), for: trashedFile)
        try write(["schemaVersion": 1, "libraryId": "lib-test-1", "createdAt": "2026-01-01T00:00:00Z"], to: root.appending(path: "_spinlab/library_identity.json"))
        try customize(fixture)
        return fixture
    }

    /// Everything below `root` (path → size and content hash), for "the source did not change" assertions.
    static func snapshot(_ root: URL) throws -> [String: String] {
        try V1TreeDigest.compute(rootURL: root, fileManager: .default).entries.reduce(into: [:]) { $0[$1.path] = $1.sha256 }
    }

    static func findingIDs(_ findings: [PreflightFinding], check: String) -> [String] {
        findings.filter { $0.check == check }.map(\.id)
    }
}

extension URL {
    func creatingParent() throws -> URL {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        return self
    }
}
