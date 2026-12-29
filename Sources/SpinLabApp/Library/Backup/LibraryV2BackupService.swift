import Foundation
import SpinLabCore

/// WP0 — consistent backup of a Storage v2 Library (design-11 §6.6.1).
///
/// One backup is one complete snapshot directory. It is built as `.partial-<UTC>/` and renamed to
/// `spinlab-backup-<UTC>/` only after every check passed, so an interrupted run can leave nothing
/// that looks like a backup. SQLite is copied with the online backup API, the other stores are
/// copied between two fingerprints (a changed fingerprint means something wrote meanwhile: retry,
/// then give up). Restore only ever goes into an empty folder.
///
/// Meant to run off the main thread: it waits for `LibraryAssetService.commitLock`, so asset
/// commits pause while the snapshot is taken.
final class LibraryV2BackupService: @unchecked Sendable {
    static let snapshotPrefix = "spinlab-backup-"
    static let partialPrefix = ".partial-"
    static let retention = 3
    static let maxCopyAttempts = 3
    static let restoredMarkerPath = "_spinlab/restored_from.json"

    let fileManager: FileManager
    let lease: LibraryWriteLease
    /// Test hook: a thrown error behaves like a crash at that point (nothing is cleaned up).
    /// `afterFileCopy` may also be used to write into the Library and simulate a concurrent writer.
    var faultHook: ((V2BackupFaultPoint) throws -> Void)?
    var importantUsageCapacity: (URL) -> Int64? = LibraryV2BackupService.volumeAvailableCapacity
    var now: () -> Date = { Date() }

    init(lease: LibraryWriteLease = .shared, fileManager: FileManager = .default) {
        self.lease = lease
        self.fileManager = fileManager
    }

    /// Bool-returning entry for `LibraryStore.syncBackup`; the failure reason is logged, never dropped.
    static func backUp(rootURL: URL, to backupURL: URL, lease: LibraryWriteLease, logger: AppLogger) -> Bool {
        do {
            _ = try LibraryV2BackupService(lease: lease).createBackup(rootURL: rootURL, backupDirectory: backupURL)
            return true
        } catch {
            logger.error(.library, "Storage v2 backup failed", metadata: ["reason": error.localizedDescription])
            return false
        }
    }

    // MARK: - Create

    @discardableResult
    func createBackup(
        rootURL: URL, backupDirectory: URL, externalItems: [V2BackupExternalItem] = []
    ) throws -> URL {
        guard lease.holdsWritableLease(for: rootURL) else { throw V2BackupError.notWritableInstance }
        try requireV2Layout(rootURL)
        let rootPath = LibraryWriteLease.canonicalPath(of: rootURL)
        let backupPath = LibraryWriteLease.canonicalPath(of: backupDirectory)
        guard backupPath != rootPath, !backupPath.hasPrefix(rootPath + "/"), !rootPath.hasPrefix(backupPath + "/") else {
            throw V2BackupError.incomplete("the backup folder overlaps the Library")
        }
        // The space check comes first: a refused backup must not create the destination folder.
        try requireSpace(rootURL: rootURL, backupDirectory: backupDirectory)
        try LibraryWriteLease.shared.ensureWritable(backupDirectory)
        try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        removeStalePartials(in: backupDirectory)

        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }

        let stamp = uniqueStamp(in: backupDirectory)
        let partialURL = backupDirectory.appending(path: Self.partialPrefix + stamp, directoryHint: .isDirectory)
        try copyConsistently(rootURL: rootURL, into: partialURL)

        let manifest = try buildManifest(rootURL: rootURL, snapshotURL: partialURL, externalItems: externalItems)
        try fault(.beforeManifest)
        try writeManifest(manifest, in: partialURL)
        try fault(.afterManifest)
        try V2BackupTree.flushAll(root: partialURL, fileManager: fileManager)
        do {
            try verifyTree(root: partialURL, manifest: manifest, allowedExtra: [V2BackupManifest.fileName])
        } catch {
            removeLeftover(partialURL)
            throw error
        }
        try fault(.beforePromote)
        let finalURL = backupDirectory.appending(path: Self.snapshotPrefix + stamp, directoryHint: .isDirectory)
        try fileManager.moveItem(at: partialURL, to: finalURL)
        try V2BackupTree.fsync(path: backupDirectory.path)
        try fault(.afterPromote)
        pruneOldBackups(in: backupDirectory)
        return finalURL
    }

    private func fault(_ point: V2BackupFaultPoint) throws { try faultHook?(point) }

    private func requireV2Layout(_ rootURL: URL) throws {
        let markerURL = rootURL.appending(path: "_spinlab/layout_version.json")
        do {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: markerURL)) as? [String: Any]
            guard object?["version"] as? Int == 2 else {
                throw V2BackupError.notV2Library("'_spinlab/layout_version.json' does not say version 2")
            }
        } catch let error as V2BackupError {
            throw error
        } catch {
            throw V2BackupError.notV2Library("'_spinlab/layout_version.json' cannot be read: \(error.localizedDescription)")
        }
        var isDirectory: ObjCBool = false
        for required in ["records/batches", "records/samples"] {
            guard fileManager.fileExists(atPath: rootURL.appending(path: required).path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw V2BackupError.notV2Library("'\(required)/' is missing")
            }
        }
        guard !fileManager.fileExists(atPath: rootURL.appending(path: "batches").path) else {
            throw V2BackupError.notV2Library("a V1 'batches/' folder exists next to the V2 records")
        }
    }

    private func requireSpace(rootURL: URL, backupDirectory: URL) throws {
        let listing = try V2BackupTree.list(root: rootURL, fileManager: fileManager, includeDatabaseFiles: true)
        let needed = Int64(Double(listing.files.values.reduce(0) { $0 + $1.size }) * 1.1)
        // The folder may not exist yet: ask the volume through its nearest existing ancestor.
        var probe = backupDirectory
        while !fileManager.fileExists(atPath: probe.path), probe.path != "/" { probe = probe.deletingLastPathComponent() }
        guard var available = importantUsageCapacity(probe) else { return }
        // Some volumes report zero for the important-usage estimate even with free blocks.
        // Require a positive ordinary capacity before replacing that zero.
        if available == 0 {
            let values = try probe.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            if let free = values.volumeAvailableCapacity, free > 0 { available = Int64(free) }
        }
        if available < needed {
            throw V2BackupError.insufficientSpace(needed: needed, available: available)
        }
    }

    static func volumeAvailableCapacity(_ url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: Consistent copy

    private func copyConsistently(rootURL: URL, into partialURL: URL) throws {
        for _ in 0..<Self.maxCopyAttempts {
            try removeIfPresent(partialURL)
            try fileManager.createDirectory(at: partialURL, withIntermediateDirectories: true)
            let before = try V2BackupTree.list(root: rootURL, fileManager: fileManager, includeDatabaseFiles: false)
            let beforePrint = V2BackupTree.fingerprint(of: before)

            let database = rootURL.appending(path: "_spinlab/\(V2BackupTree.databaseName)")
            if fileManager.fileExists(atPath: database.path) {
                let target = partialURL.appending(path: "_spinlab/\(V2BackupTree.databaseName)")
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                do { try V2BackupSQLite.onlineBackup(from: database, to: target) } catch {
                    throw V2BackupError.incomplete(error.localizedDescription)
                }
            }
            try fault(.afterDatabaseSnapshot)

            for directory in before.directories.sorted() {
                try fileManager.createDirectory(at: partialURL.appending(path: directory), withIntermediateDirectories: true)
            }
            var copied = 0
            var vanished = false
            for path in before.files.keys.sorted() {
                let destination = partialURL.appending(path: path)
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                do { try fileManager.copyItem(at: rootURL.appending(path: path), to: destination) } catch {
                    // A file that disappeared mid-copy is a writer at work; anything else is a real failure.
                    guard !fileManager.fileExists(atPath: rootURL.appending(path: path).path) else {
                        throw V2BackupError.incomplete("cannot copy '\(path)': \(error.localizedDescription)")
                    }
                    vanished = true
                    break
                }
                copied += 1
                if copied == 1 { try fault(.duringFileCopy) }
            }
            try fault(.afterFileCopy)
            let afterPrint = try V2BackupTree.fingerprint(root: rootURL, fileManager: fileManager)
            if !vanished, beforePrint == afterPrint { return }
        }
        removeLeftover(partialURL)
        throw V2BackupError.unstableLibrary
    }

    // MARK: Manifest

    private func buildManifest(
        rootURL: URL, snapshotURL: URL, externalItems: [V2BackupExternalItem]
    ) throws -> V2BackupManifest {
        let listing = try V2BackupTree.list(root: snapshotURL, fileManager: fileManager, includeDatabaseFiles: true)
        var entries: [V2BackupFileEntry] = []
        for path in listing.files.keys.sorted() {
            let url = snapshotURL.appending(path: path)
            entries.append(V2BackupFileEntry(path: path, size: listing.files[path]!.size, sha256: try V2BackupTree.sha256Hex(of: url)))
        }
        return V2BackupManifest(
            formatVersion: V2BackupManifest.currentFormatVersion,
            createdAtUTC: Self.isoFormatter.string(from: now()),
            appVersion: AppVersion.current,
            layoutVersion: 2,
            libraryId: try Self.libraryID(rootURL: rootURL),
            directories: listing.directories.sorted(),
            files: entries,
            assetCounts: try Self.assetCounts(snapshotURL: snapshotURL, fileManager: fileManager),
            externalItems: externalItems
        )
    }

    private func writeManifest(_ manifest: V2BackupManifest, in snapshotURL: URL) throws {
        let encoder = LibraryJSON.encoder(.manifest)
        try AtomicFileWriter.writeInExistingDirectory(encoder.encode(manifest), to: snapshotURL.appending(path: V2BackupManifest.fileName))
    }

    private static func libraryID(rootURL: URL) throws -> String? {
        let url = rootURL.appending(path: "_spinlab/library_identity.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["libraryId"] as? String
        } catch {
            throw V2BackupError.incomplete("'_spinlab/library_identity.json' is unreadable: \(error.localizedDescription)")
        }
    }

    private static func assetCounts(snapshotURL: URL, fileManager: FileManager) throws -> V2BackupAssetCounts {
        let database = snapshotURL.appending(path: "_spinlab/\(V2BackupTree.databaseName)")
        guard fileManager.fileExists(atPath: database.path) else {
            return V2BackupAssetCounts(assets: 0, datasets: 0, plots: 0, pendingOperations: 0)
        }
        func count(_ sql: String) throws -> Int {
            Int(try V2BackupSQLite.query(at: database, sql: sql).first?.first.flatMap { $0 } ?? "0") ?? 0
        }
        return V2BackupAssetCounts(
            assets: try count("SELECT COUNT(*) FROM assets;"),
            datasets: try count("SELECT COUNT(*) FROM assets WHERE kind = 'dataset';"),
            plots: try count("SELECT COUNT(*) FROM assets WHERE kind = 'plot';"),
            pendingOperations: try count("SELECT COUNT(*) FROM asset_operations WHERE state = 'pending';")
        )
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private func uniqueStamp(in directory: URL) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
        var date = now()
        while true {
            let stamp = formatter.string(from: date)
            let taken = [Self.snapshotPrefix, Self.partialPrefix].contains {
                fileManager.fileExists(atPath: directory.appending(path: $0 + stamp).path)
            }
            if !taken { return stamp }
            date = date.addingTimeInterval(0.001)
        }
    }

    // MARK: - Verify

    /// Checks a finished snapshot on its own: the manifest, every file, the database and the files the
    /// database says are ready. Throws `verificationFailed` with the offending paths.
    @discardableResult
    func verifyBackup(at snapshotURL: URL) throws -> V2BackupManifest {
        let manifest = try readManifest(at: snapshotURL)
        try verifyTree(root: snapshotURL, manifest: manifest, allowedExtra: [V2BackupManifest.fileName])
        return manifest
    }

    func readManifest(at snapshotURL: URL) throws -> V2BackupManifest {
        let url = snapshotURL.appending(path: V2BackupManifest.fileName)
        guard fileManager.fileExists(atPath: url.path) else { throw V2BackupError.noSuchBackup(snapshotURL.path) }
        let manifest: V2BackupManifest
        do {
            manifest = try JSONDecoder().decode(V2BackupManifest.self, from: Data(contentsOf: url))
        } catch {
            throw V2BackupError.verificationFailed(["\(V2BackupManifest.fileName) is not readable"])
        }
        guard manifest.formatVersion == V2BackupManifest.currentFormatVersion else {
            throw V2BackupError.unknownFormat(manifest.formatVersion)
        }
        return manifest
    }

    func verifyTree(root: URL, manifest: V2BackupManifest, allowedExtra: Set<String>) throws {
        var failures: [String] = []
        let listing = try V2BackupTree.list(root: root, fileManager: fileManager, includeDatabaseFiles: true)
        let listed = Set(listing.files.keys)
        let expected = Set(manifest.files.map(\.path))
        for path in listed.subtracting(expected).subtracting(allowedExtra).sorted() { failures.append("unexpected file \(path)") }
        for directory in manifest.directories where !listing.directories.contains(directory) { failures.append("missing folder \(directory)") }
        for entry in manifest.files {
            guard let found = listing.files[entry.path] else { failures.append("missing \(entry.path)"); continue }
            guard found.size == entry.size else { failures.append("wrong size \(entry.path)"); continue }
            do {
                if try V2BackupTree.sha256Hex(of: root.appending(path: entry.path)) != entry.sha256 {
                    failures.append("changed content \(entry.path)")
                }
            } catch {
                failures.append("unreadable \(entry.path)")
            }
        }
        guard manifest.layoutVersion == 2, manifest.files.contains(where: { $0.path == "_spinlab/layout_version.json" }) else {
            throw V2BackupError.verificationFailed(failures + ["not a layout 2 Library"])
        }
        if failures.isEmpty { failures += databaseProblems(root: root, manifest: manifest) }
        guard failures.isEmpty else { throw V2BackupError.verificationFailed(failures) }
    }

    private func databaseProblems(root: URL, manifest: V2BackupManifest) -> [String] {
        let relative = "_spinlab/\(V2BackupTree.databaseName)"
        guard manifest.files.contains(where: { $0.path == relative }) else { return [] }
        let database = root.appending(path: relative)
        var failures: [String] = []
        do {
            let check = try V2BackupSQLite.query(at: database, sql: "PRAGMA integrity_check;")
            if check.count != 1 || check.first?.first ?? nil != "ok" { return ["database integrity_check is not ok"] }
            let hashes = Dictionary(uniqueKeysWithValues: manifest.files.map { ($0.path, $0) })
            let rows = try V2BackupSQLite.query(at: database, sql: "SELECT storage_rel_path, files_json FROM assets WHERE status = 'ready';")
            for row in rows {
                guard let base = row.first ?? nil, let json = row.last ?? nil else {
                    failures.append("an asset row is unreadable")
                    continue
                }
                let files: [AssetFileEntry]
                do { files = try JSONDecoder().decode([AssetFileEntry].self, from: Data(json.utf8)) } catch {
                    failures.append("the file list of \(base) is unreadable")
                    continue
                }
                for file in files {
                    let path = base + "/" + file.name
                    guard let entry = hashes[path], entry.sha256 == file.sha256, entry.size == file.size else {
                        failures.append("registered file \(path) is missing or differs")
                        continue
                    }
                }
            }
        } catch {
            failures.append("database cannot be checked: \(error.localizedDescription)")
        }
        return failures
    }

    // MARK: - List and retention

    /// Complete snapshots, newest first. `.partial-*` folders and anything without a manifest are never listed.
    func listBackups(in backupDirectory: URL) -> [URL] {
        let names: [String]
        do { names = try fileManager.contentsOfDirectory(atPath: backupDirectory.path) } catch {
            return [] // failure-handled: a folder that cannot be read has no backups to offer; restore needs an explicit, verified snapshot
        }
        return names.filter { $0.hasPrefix(Self.snapshotPrefix) }
            .sorted(by: >)
            .map { backupDirectory.appending(path: $0, directoryHint: .isDirectory) }
            .filter { fileManager.fileExists(atPath: $0.appending(path: V2BackupManifest.fileName).path) }
    }

    private func removeStalePartials(in directory: URL) {
        let names: [String]
        do { names = try fileManager.contentsOfDirectory(atPath: directory.path) } catch {
            return // failure-handled: the backup that follows writes into this folder and reports the real problem
        }
        for name in names where name.hasPrefix(Self.partialPrefix) { removeLeftover(directory.appending(path: name)) }
    }

    private func removeIfPresent(_ url: URL) throws {
        if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
    }

    /// A leftover that cannot be removed is never listed as a backup and is retried by the next run.
    private func removeLeftover(_ url: URL) {
        do { try removeIfPresent(url) } catch {
            return // failure-handled: a .partial folder or an expired snapshot is ignored by every reader and removed next time
        }
    }

    /// Runs only after a new snapshot passed verification, so the newest verified one is never deleted.
    private func pruneOldBackups(in directory: URL) {
        for stale in listBackups(in: directory).dropFirst(Self.retention) { removeLeftover(stale) }
    }
}
