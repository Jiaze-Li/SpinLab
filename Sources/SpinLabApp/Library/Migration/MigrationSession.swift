import Foundation
import SpinLabCore

/// WP8 — one migration run of a V1 Library into a new V2 copy (design-11 §6.2, §6.4, §6.6.2).
///
/// The run is a sequence of steps that the same process drives and that all happen under the
/// source's freeze lock, which this object holds until the tombstone is written:
/// `freeze` → `preflight` → `build` (builds, reconciles, hands the copy over) → `completeHandover`, which writes the tombstone
/// in the same run once the user has switched. Only a crashed run is finished by a later one (`completeInterruptedHandover`).
/// The source is only ever read; its single write is the tombstone. No SpinLab window, background
/// task or `SpinLabAppState` exists in this process.
final class MigrationSession {
    struct Options {
        var sourceRoot: URL
        var targetRoot: URL
        var reportDirectory: URL
        var acceptedFindingIDs: Set<String> = []
        var dispositionPolicy: DispositionListPolicy
        var externalItems: [MigrationPreflight.ExternalItem] = []
        /// Which workflows are standardized through a mapping profile; nil keeps the app's own configuration.
        var mappingConfiguration: MeasurementMappingConfiguration?
    }

    enum Phase: Equatable { case created, frozen, preflighted, handedOff, tombstoned }

    struct PreflightOutcome {
        let findings: [PreflightFinding]
        /// Blocking findings nobody has decided on yet.
        let unresolved: [PreflightFinding]
    }

    static let originPath = "_spinlab/migration_origin.json"

    private struct Origin: Codable {
        var migrationID: String
        var sourceTreeDigest: String
        var completedAtUTC: String
    }

    let options: Options
    let frozenLease: LibraryWriteLease
    let targetLease: LibraryWriteLease
    let fileManager: FileManager
    var faultHook: ((MigrationFaultPoint) throws -> Void)?
    private(set) var phase: Phase = .created
    private(set) var migrationID = "mig-" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12))
    private(set) var reportDirectory: URL
    private var baseline: V1TreeDigest?
    private var scan: V1LibraryScan?
    private var dispositionList: ThreeOmegaDispositionList?
    private var findings: [PreflightFinding] = []
    private var startedAt = MigrationMarkers.utcNow()

    /// `frozenLease` holds the source (default lock folder, so another SpinLab opening it is read-only);
    /// `targetLease` is the process lease the ingest services consult for the copy.
    init(
        options: Options, frozenLease: LibraryWriteLease = LibraryWriteLease(),
        targetLease: LibraryWriteLease = .shared, fileManager: FileManager = .default
    ) {
        self.options = options
        self.frozenLease = frozenLease
        self.targetLease = targetLease
        self.fileManager = fileManager
        self.reportDirectory = options.reportDirectory
    }

    private func fault(_ point: MigrationFaultPoint) throws { try faultHook?(point) }
    private func require(_ expected: Phase, _ action: String) throws {
        guard phase == expected else { throw MigrationError.wrongPhase("\(action) needs the run to be \(expected), it is \(phase)") }
    }

    // MARK: 0. Freeze

    func freeze() throws {
        try require(.created, "freezing")
        let source = Self.canonical(options.sourceRoot), target = Self.canonical(options.targetRoot), report = Self.canonical(reportDirectory)
        guard source != target, !target.hasPrefix(source + "/"), !source.hasPrefix(target + "/") else { throw MigrationError.targetInsideSource }
        for library in [source, target] where report == library || report.hasPrefix(library + "/") { throw MigrationError.reportDirectoryInsideLibrary }

        switch LibraryLayoutRouter.resolve(rootURL: options.sourceRoot) {
        case .v1: break
        case .v2: throw MigrationError.sourceNotV1("it is already a V2 Library")
        case .uninitialized: throw MigrationError.sourceNotV1("nothing is there")
        case let .invalid(error): throw MigrationError.sourceNotV1(error.localizedDescription)
        }
        if let tombstone = try MigrationMarkers.read(MigrationTombstone.self, at: MigrationMarkers.tombstoneURL(options.sourceRoot), fileManager: fileManager) {
            throw MigrationError.sourceAlreadyMigrated(tombstone.migratedTo)
        }
        if let earlier = try MigrationMarkers.read(MigrationSentinel.self, at: MigrationMarkers.sentinelURL(options.targetRoot), fileManager: fileManager) {
            // A resumed run keeps the id and the report folder of the first one.
            migrationID = earlier.migrationID
            startedAt = earlier.startedAtUTC
            reportDirectory = URL(fileURLWithPath: earlier.reportDirectory, isDirectory: true)
            guard fileManager.fileExists(atPath: reportDirectory.path) else { throw MigrationError.reportMissing(earlier.reportDirectory) }
        }
        guard frozenLease.acquire(rootURL: options.sourceRoot) == .writable else {
            frozenLease.release()
            throw MigrationError.sourceInUse
        }
        baseline = try V1TreeDigest.compute(rootURL: options.sourceRoot, fileManager: fileManager)
        phase = .frozen
    }

    // MARK: 1. Preflight

    func preflight() throws -> PreflightOutcome {
        try require(.frozen, "the preflight")
        switch options.dispositionPolicy {
        case .notApplicable: dispositionList = nil
        case let .required(url, digest): dispositionList = try ThreeOmegaDispositionList.load(from: url, expectedDigest: digest, fileManager: fileManager)
        }
        let scanned = V1LibraryScanner(fileManager: fileManager).scan(rootURL: options.sourceRoot)
        if let list = dispositionList {
            let unmatched = list.unmatchedEntryCount(in: scanned)
            guard unmatched == 0 else {
                throw MigrationError.dispositionList("\(unmatched) of its \(list.dispositionBySHA256.count) files are not measurement files of this Library")
            }
        }
        scan = scanned
        findings = MigrationPreflight(scan: scanned, externalItems: options.externalItems, fileManager: fileManager).run()
        phase = .preflighted
        try report(status: "preflight", build: MigrationBuildResult(), differences: []).write(to: reportDirectory, fileManager: fileManager)
        return PreflightOutcome(findings: findings, unresolved: unresolvedFindings())
    }

    private func unresolvedFindings() -> [PreflightFinding] {
        findings.filter { $0.severity == .blocking && !options.acceptedFindingIDs.contains($0.id) }
    }

    // MARK: 2. Build, reconcile, hand over

    @discardableResult
    func build() throws -> MigrationBuildResult {
        try require(.preflighted, "building")
        guard let scan, let baseline else { throw MigrationError.wrongPhase("there is no preflight") }
        let unresolved = unresolvedFindings()
        guard unresolved.isEmpty else { throw MigrationError.preflightBlocked(unresolved.map(\.id)) }
        guard targetLease.acquire(rootURL: options.targetRoot) == .writable else {
            targetLease.release()
            throw MigrationError.wrongPhase("the target folder is open in another SpinLab")
        }
        let service = LibraryAssetService(libraryStore: LibraryStore(), fileManager: fileManager)
        if let configuration = options.mappingConfiguration { service.mappingConfiguration = configuration }
        let builder = V2LibraryBuilder(scan: scan, targetRoot: options.targetRoot, service: service, dispositions: dispositionList, fileManager: fileManager)
        builder.faultHook = faultHook
        let sentinel = MigrationSentinel(
            migrationID: migrationID, sourceLibraryId: Self.libraryID(in: scan),
            reportDirectory: reportDirectory.path, startedAtUTC: startedAt
        )
        try builder.prepareTarget(sentinel: sentinel)
        let result = try builder.build()

        try fault(.beforeReconcile)
        let differences = try MigrationReconciler(scan: scan, build: result, targetRoot: options.targetRoot, service: service, fileManager: fileManager).differences()
        try fault(.afterReconcile)
        guard differences.isEmpty else {
            try report(status: "reconcile-failed", build: result, differences: differences).write(to: reportDirectory, fileManager: fileManager)
            throw MigrationError.reconcileFailed(differences)
        }
        // The source may only have been read: any difference means something bypassed the freeze lock.
        let changed = try V1TreeDigest.compute(rootURL: options.sourceRoot, fileManager: fileManager).differences(from: baseline)
        guard changed.isEmpty else { throw MigrationError.sourceChanged(changed) }

        try MigrationMarkers.write(
            Origin(migrationID: migrationID, sourceTreeDigest: baseline.digest, completedAtUTC: MigrationMarkers.utcNow()),
            to: options.targetRoot.appending(path: Self.originPath), fileManager: fileManager
        )
        try writeTargetManifest()
        try report(status: "built", build: result, differences: []).write(to: reportDirectory, fileManager: fileManager)

        try fault(.beforeSentinelRemoval)
        try fileManager.removeItem(at: MigrationMarkers.sentinelURL(options.targetRoot))
        try fault(.afterSentinelRemoval)
        // The copy is complete: give its lease back so the app can take it, while the source stays frozen.
        targetLease.release()
        phase = .handedOff
        return result
    }

    private func writeTargetManifest() throws {
        let entries = try MigrationTargetManifest.compute(rootURL: options.targetRoot, fileManager: fileManager)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(to: MigrationReport.targetManifestURL(directory: reportDirectory, migrationID: migrationID), options: .atomic)
    }

    // MARK: 3. Tombstone

    /// The normal path (design-11 §6.6.2-6): the same run, still holding the source lock it took at the freeze,
    /// writes the tombstone once the user has switched to the copy. The lock is never released in between, so
    /// the source cannot have changed; the digest is checked again only as a safety net.
    func completeHandover() throws {
        try require(.handedOff, "writing the tombstone")
        guard let baseline else { throw MigrationError.wrongPhase("there is no preflight") }
        let changed = try V1TreeDigest.compute(rootURL: options.sourceRoot, fileManager: fileManager).differences(from: baseline)
        guard changed.isEmpty else { throw MigrationError.sourceChanged(changed) }
        try writeTombstone()
    }

    /// The recovery path after a crash between the hand-over and the tombstone: a fresh run takes the source
    /// lock again and writes the tombstone, the one write into the source, but only for a finished copy made
    /// from this very source (checked by digest, because the lock was released when the first run died).
    func completeInterruptedHandover() throws {
        try require(.frozen, "completing a hand-over")
        guard let baseline,
              let origin = try MigrationMarkers.read(Origin.self, at: options.targetRoot.appending(path: Self.originPath), fileManager: fileManager),
              !fileManager.fileExists(atPath: MigrationMarkers.sentinelURL(options.targetRoot).path),
              LibraryLayoutRouter.resolve(rootURL: options.targetRoot).isV2 else {
            throw MigrationError.wrongPhase("the target is not a finished copy of this migration")
        }
        guard origin.sourceTreeDigest == baseline.digest else { throw MigrationError.sourceChanged(["the source differs from the one that was copied"]) }
        migrationID = origin.migrationID
        try writeTombstone()
    }

    private func writeTombstone() throws {
        try fault(.beforeTombstone)
        try MigrationMarkers.write(
            MigrationTombstone(
                direction: .migrated, migratedTo: options.targetRoot.path, migrationID: migrationID,
                writtenAtUTC: MigrationMarkers.utcNow(), reportDirectory: reportDirectory.path
            ),
            to: MigrationMarkers.tombstoneURL(options.sourceRoot), fileManager: fileManager
        )
        try fault(.afterTombstone)
        frozenLease.release()
        phase = .tombstoned
    }

    /// Gives the source lock back without a tombstone (an abandoned run).
    func abandon() {
        frozenLease.release()
        targetLease.release()
    }

    // MARK: Helpers

    private func report(status: String, build: MigrationBuildResult, differences: [String]) throws -> MigrationReport {
        guard let baseline, let scan else { throw MigrationError.wrongPhase("there is no preflight") }
        var report = MigrationReport(
            migrationID: migrationID, status: status, startedAtUTC: startedAt, appVersion: AppVersion.current,
            sourceRoot: options.sourceRoot.path, targetRoot: options.targetRoot.path, sourceTreeDigest: baseline.digest,
            sourceFiles: baseline.entries, dispositionList: dispositionList.map { "verified, digest \($0.digest)" } ?? "not applicable (stated by the caller)",
            acceptedDecisions: options.acceptedFindingIDs.sorted(), findings: findings
        )
        report.samples = build.samples
        report.sources = build.sources
        report.notMigrated = MigrationReport.notMigratedCounts(from: findings)
        report.differences = differences
        _ = scan
        return report
    }

    private static func libraryID(in scan: V1LibraryScan) -> String? {
        guard let file = scan.libraryFiles.first(where: { $0.relativePath == "_spinlab/library_identity.json" }) else { return nil }
        do {
            return (try JSONSerialization.jsonObject(with: file.data) as? [String: Any])?["libraryId"] as? String
        } catch {
            return "unreadable: \(error.localizedDescription)"
        }
    }

    private static func canonical(_ url: URL) -> String { LibraryWriteLease.canonicalPath(of: url) }
}
