import Foundation
import SpinLabCore

/// WP8 — rolling back to the V1 source after the switch (design-11 §6.4 item 3, §6.6.2-7).
///
/// Order is chosen so that at no moment are both Libraries writable: the copy gets its own tombstone
/// first, then the source's tombstone is removed. Between the two steps both are read-only.
/// What was written to the copy after the hand-over is listed first and kept; nothing is copied back.
enum MigrationRollback {
    struct Outcome: Equatable {
        /// What changed in the copy since it was handed over (added / changed / removed files).
        var writesAfterSwitch: [String]
        var alreadyRolledBack: Bool
        /// The report folder of the migration (it holds the settings from before the switch), when known.
        var reportDirectory: URL?
    }

    static func run(
        sourceRoot: URL, targetRoot: URL, frozenLease: LibraryWriteLease = LibraryWriteLease(),
        targetLease: LibraryWriteLease = LibraryWriteLease(), fileManager: FileManager = .default, faultHook: ((MigrationFaultPoint) throws -> Void)? = nil
    ) throws -> Outcome {
        guard frozenLease.acquire(rootURL: sourceRoot) == .writable else {
            frozenLease.release()
            throw MigrationError.sourceInUse
        }
        defer { frozenLease.release() }
        // The copy may be open and writable in a running SpinLab: tombstoning it underneath would leave that
        // app writing into a Library that is about to be read-only. Taking its lease proves nobody has it open.
        guard targetLease.acquire(rootURL: targetRoot) == .writable else {
            targetLease.release()
            throw MigrationError.copyInUse
        }
        defer { targetLease.release() }
        let sourceTombstoneURL = MigrationMarkers.tombstoneURL(sourceRoot)
        let targetTombstoneURL = MigrationMarkers.tombstoneURL(targetRoot)
        guard let sourceTombstone = try MigrationMarkers.read(MigrationTombstone.self, at: sourceTombstoneURL, fileManager: fileManager) else {
            // A rerun after the last step finished has nothing left to do.
            if let target = try MigrationMarkers.read(MigrationTombstone.self, at: targetTombstoneURL, fileManager: fileManager), target.direction == .rolledBack {
                return Outcome(writesAfterSwitch: [], alreadyRolledBack: true, reportDirectory: target.reportDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) })
            }
            throw MigrationError.rollbackRefused("the source Library carries no migration tombstone")
        }
        guard sourceTombstone.direction == .migrated, LibraryWriteLease.canonicalPath(of: URL(fileURLWithPath: sourceTombstone.migratedTo)) == LibraryWriteLease.canonicalPath(of: targetRoot),
              let reportPath = sourceTombstone.reportDirectory else {
            throw MigrationError.rollbackRefused("the tombstone does not point at this copy")
        }
        let reportDirectory = URL(fileURLWithPath: reportPath, isDirectory: true)
        let writes = try listWritesAfterSwitch(targetRoot: targetRoot, reportDirectory: reportDirectory, migrationID: sourceTombstone.migrationID, fileManager: fileManager)

        try faultHook?(.rollbackBeforeTargetTombstone)
        if !fileManager.fileExists(atPath: targetTombstoneURL.path) {
            try MigrationMarkers.write(
                MigrationTombstone(
                    direction: .rolledBack, migratedTo: sourceRoot.path, migrationID: sourceTombstone.migrationID,
                    writtenAtUTC: MigrationMarkers.utcNow(), reportDirectory: reportPath
                ),
                to: targetTombstoneURL, fileManager: fileManager
            )
        }
        try faultHook?(.rollbackAfterTargetTombstone)
        try fileManager.removeItem(at: sourceTombstoneURL)
        try faultHook?(.rollbackAfterSourceTombstoneRemoved)
        return Outcome(writesAfterSwitch: writes, alreadyRolledBack: false, reportDirectory: reportDirectory)
    }

    /// Written to the report folder before anything is changed, so the list survives an interrupted rollback.
    private static func listWritesAfterSwitch(
        targetRoot: URL, reportDirectory: URL, migrationID: String, fileManager: FileManager
    ) throws -> [String] {
        let manifestURL = MigrationReport.targetManifestURL(directory: reportDirectory, migrationID: migrationID)
        guard fileManager.fileExists(atPath: manifestURL.path) else {
            throw MigrationError.rollbackRefused("the report folder with the copy's manifest cannot be found")
        }
        let baseline = try JSONDecoder().decode([V1TreeDigest.Entry].self, from: Data(contentsOf: manifestURL))
        let writes = MigrationTargetManifest.changes(since: baseline, now: try MigrationTargetManifest.compute(rootURL: targetRoot, fileManager: fileManager))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(writes).write(to: MigrationReport.postSwitchWritesURL(directory: reportDirectory, migrationID: migrationID), options: .atomic)
        return writes
    }
}
