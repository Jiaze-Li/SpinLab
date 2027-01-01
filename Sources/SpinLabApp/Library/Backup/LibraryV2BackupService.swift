import Foundation
import SpinLabCore

/// Backup of a Storage v2 Library: a plain copy of all of it, measurement data included.
///
/// One backup is one complete snapshot directory. It is built as `.partial-<UTC>/` and renamed to
/// `spinlab-backup-<UTC>/` only after every check passed, so an interrupted run can leave nothing that looks
/// like a backup. SQLite is copied with the online backup API. The other files are copied between two
/// fingerprints: a change means that something wrote meanwhile, and no backup is made. Restore only ever goes
/// into an empty folder.
///
/// Meant to run off the main thread: asset commits pause while the files are copied.
final class LibraryV2BackupService: @unchecked Sendable {
    /// The `spinlab-catalogue-…` snapshots of v7.67 left measurement data out: they are never listed, deleted or restored here.
    static let snapshotPrefix = "spinlab-backup-"
    static let partialPrefix = ".partial-"
    /// One run at a time in this process. Taken before `LibraryAssetService.commitLock`.
    private static let runLock = NSLock()
    static let restoredMarkerPath = "_spinlab/restored_from.json"

    let fileManager: FileManager
    let lease: LibraryWriteLease
    var freeze: BackupFreeze?
    /// Test hook: runs after the files were copied, to write into the Library or to fail there.
    var afterFileCopy: () throws -> Void = {}
    var importantUsageCapacity: (URL) -> Int64? = LibraryV2BackupService.volumeAvailableCapacity
    var now: () -> Date = { Date() }

    init(lease: LibraryWriteLease = .shared, fileManager: FileManager = .default) {
        self.lease = lease
        self.fileManager = fileManager
    }

    // MARK: - Create

    enum Outcome: Sendable, Equatable {
        case created, unchanged, frozen(URL), unchangedFrozen(URL)
    }

    private static let syncLock = NSLock()

    func sync(rootURL: URL, backupDirectory: URL) throws -> Outcome {
        Self.syncLock.lock()
        defer { Self.syncLock.unlock() }
        if let freeze = try freeze ?? BackupFreeze.installed(in: backupDirectory) {
            return try syncFrozen(root: rootURL, directory: backupDirectory, client: freeze)
        }
        let previous = listBackups(in: backupDirectory).first
        let saved = try createBackup(rootURL: rootURL, backupDirectory: backupDirectory, comparing: previous)
        return saved == previous ? .unchanged : .created
    }

    @discardableResult
    func createBackup(rootURL: URL, backupDirectory: URL, comparing previous: URL? = nil) throws -> URL {
        guard lease.holdsWritableLease(for: rootURL) else { throw V2BackupError.notWritableInstance }
        let layout = LibraryLayoutRouter.resolve(rootURL: rootURL, fileManager: fileManager)
        if case let .invalid(problem) = layout { throw V2BackupError.notV2Library(problem.localizedDescription) }
        guard layout == .v2 else { throw V2BackupError.notV2Library("it has no Storage v2 layout marker") }
        let rootPath = LibraryWriteLease.canonicalPath(of: rootURL)
        let backupPath = LibraryWriteLease.canonicalPath(of: backupDirectory)
        guard backupPath != rootPath, !backupPath.hasPrefix(rootPath + "/"), !rootPath.hasPrefix(backupPath + "/") else {
            throw V2BackupError.incomplete("the backup folder overlaps the Library")
        }
        try LibraryWriteLease.shared.ensureWritable(backupDirectory)

        // From here to the end: the partial folder of another run that has not finished is not stale.
        Self.runLock.lock()
        defer { Self.runLock.unlock() }
        // Before the space check, or what an interrupted run left behind could block every later one.
        removeStalePartials(in: backupDirectory)
        // Before the folder is made: a refused backup must not create it.
        try requireSpace(rootURL: rootURL, backupDirectory: backupDirectory)
        try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let stamp = uniqueStamp(in: backupDirectory)
        let partialURL = backupDirectory.appending(path: Self.partialPrefix + stamp, directoryHint: .isDirectory)
        do {
            // Imports and saves wait only for the copy, not for the checks after it.
            try LibraryAssetService.commitLock.withLock { try copyFiles(rootURL: rootURL, into: partialURL) }
            let manifest = try buildManifest(rootURL: rootURL, snapshotURL: partialURL)
            try AtomicFileWriter.writeInExistingDirectory(
                LibraryJSON.encoder(.manifest).encode(manifest), to: partialURL.appending(path: V2BackupManifest.fileName)
            )
            try V2BackupTree.flushAll(root: partialURL, fileManager: fileManager)
            try verifyTree(root: partialURL, manifest: manifest, allowedExtra: [V2BackupManifest.fileName])
            if let previous, let verified = try? verifyBackup(at: previous), manifest.sameContents(as: verified) {
                try fileManager.removeItem(at: partialURL)
                return previous
            }
        } catch {
            removeLeftover(partialURL)
            throw error
        }
        let finalURL = backupDirectory.appending(path: Self.snapshotPrefix + stamp, directoryHint: .isDirectory)
        try fileManager.moveItem(at: partialURL, to: finalURL)
        try V2BackupTree.fsync(path: backupDirectory.path)
        return finalURL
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

    private func copyFiles(rootURL: URL, into partialURL: URL) throws {
        let before = try V2BackupTree.list(root: rootURL, fileManager: fileManager, includeDatabaseFiles: false)
        for directory in before.directories.sorted() {
            try fileManager.createDirectory(at: partialURL.appending(path: directory), withIntermediateDirectories: true)
        }
        let database = LibraryAssetDatabase.databaseURL(rootURL: rootURL)
        if fileManager.fileExists(atPath: database.path) {
            try V2BackupSQLite.onlineBackup(from: database, to: LibraryAssetDatabase.databaseURL(rootURL: partialURL))
        }
        for path in before.files.keys.sorted() {
            do { try fileManager.copyItem(at: rootURL.appending(path: path), to: partialURL.appending(path: path)) } catch {
                // A file that disappeared mid-copy is a writer at work; anything else is a real failure.
                guard fileManager.fileExists(atPath: rootURL.appending(path: path).path) else { throw V2BackupError.unstableLibrary }
                let folderIsThere = fileManager.fileExists(atPath: partialURL.appending(path: path).deletingLastPathComponent().path)
                let reason = folderIsThere ? error.localizedDescription : "something else removed the unfinished backup from the backup folder"
                throw V2BackupError.incomplete("cannot copy '\(path)': \(reason)")
            }
        }
        try afterFileCopy()
        guard V2BackupTree.fingerprint(of: before) == (try V2BackupTree.fingerprint(root: rootURL, fileManager: fileManager)) else {
            throw V2BackupError.unstableLibrary
        }
    }

    // MARK: Manifest

    private func buildManifest(rootURL: URL, snapshotURL: URL) throws -> V2BackupManifest {
        let listing = try V2BackupTree.list(root: snapshotURL, fileManager: fileManager, includeDatabaseFiles: true)
        let entries = try listing.files.sorted { $0.key < $1.key }.map { path, file in
            V2BackupFileEntry(path: path, size: file.size, sha256: try V2BackupTree.sha256Hex(of: snapshotURL.appending(path: path)))
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return V2BackupManifest(
            formatVersion: V2BackupManifest.currentFormatVersion,
            createdAtUTC: formatter.string(from: now()),
            appVersion: AppVersion.current,
            layoutVersion: 2,
            libraryId: try Self.libraryID(rootURL: rootURL),
            directories: listing.directories.sorted(),
            files: entries
        )
    }

    static func libraryID(rootURL: URL) throws -> String? {
        let url = rootURL.appending(path: "_spinlab/library_identity.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["libraryId"] as? String
        } catch {
            throw V2BackupError.incomplete("'_spinlab/library_identity.json' is unreadable: \(error.localizedDescription)")
        }
    }

    private static func stampFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
        return formatter
    }

    /// When a snapshot was made, by its name.
    static func date(of snapshot: URL) -> Date? {
        let name = snapshot.lastPathComponent
        return stampFormatter().date(from: FrozenSnapshot.stamp(of: name) ?? String(name.dropFirst(snapshotPrefix.count)))
    }

    private func uniqueStamp(in directory: URL) -> String {
        let formatter = Self.stampFormatter()
        var date = now()
        // An unfinished folder that could not be removed keeps its name to itself.
        while [Self.snapshotPrefix, Self.partialPrefix].contains(where: { fileManager.fileExists(atPath: directory.appending(path: $0 + formatter.string(from: date)).path) }) {
            date = date.addingTimeInterval(0.001)
        }
        return formatter.string(from: date)
    }

    // MARK: - Verify

    /// Checks a finished snapshot on its own: the manifest, every file, the database, and that every file the
    /// database says is ready is in the snapshot. Throws `verificationFailed` with the offending paths.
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
        let expected = Set(manifest.files.map(\.path))
        for path in Set(listing.files.keys).subtracting(expected).subtracting(allowedExtra).sorted() { failures.append("unexpected file \(path)") }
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
        guard manifest.layoutVersion == 2, expected.contains("_spinlab/layout_version.json") else {
            throw V2BackupError.verificationFailed(failures + ["not a layout 2 Library"])
        }
        if failures.isEmpty { failures += databaseProblems(root: root, manifest: manifest) }
        guard failures.isEmpty else { throw V2BackupError.verificationFailed(failures) }
    }

    private func databaseProblems(root: URL, manifest: V2BackupManifest) -> [String] {
        let database = LibraryAssetDatabase.databaseURL(rootURL: root)
        guard fileManager.fileExists(atPath: database.path) else { return [] }
        do {
            let check = try V2BackupSQLite.query(at: database, sql: "PRAGMA integrity_check;")
            if check.count != 1 || check.first?.first ?? nil != "ok" { return ["database integrity_check is not ok"] }
            let listed = Dictionary(manifest.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            return try V2BackupSQLite.query(at: database, sql: "SELECT storage_rel_path, files_json FROM assets WHERE status = 'ready';")
                .flatMap { row in
                    guard let folder = row[0] else { throw LibraryAssetError.databaseCorrupt("an asset row is unreadable") }
                    return try AssetFileEntry.decodeList(row[1]).map {
                        V2BackupFileEntry(path: "\(folder)/\($0.name)", size: $0.size, sha256: $0.sha256)
                    }
                }
                .filter { listed[$0.path] != $0 }.map { "registered file \($0.path) is missing or differs" }
        } catch {
            return ["database cannot be checked: \(error.localizedDescription)"]
        }
    }

    // MARK: - List and clean up

    /// Complete snapshots, newest first. `.partial-*` folders and anything without a manifest are never listed.
    func listBackups(in backupDirectory: URL) -> [URL] {
        let names = names(in: backupDirectory)
        let frozen = names.filter { $0.hasPrefix(FrozenSnapshot.prefix) && FrozenSnapshot.stamp(of: $0) != nil }
        if !frozen.isEmpty {
            return frozen.sorted(by: >).map { backupDirectory.appending(path: $0, directoryHint: .notDirectory) }
        }
        return names.filter { $0.hasPrefix(Self.snapshotPrefix) }
            .sorted(by: >)
            .map { backupDirectory.appending(path: $0, directoryHint: .isDirectory) }
            .filter { fileManager.fileExists(atPath: $0.appending(path: V2BackupManifest.fileName).path) }
    }

    private func removeStalePartials(in directory: URL) {
        for name in names(in: directory) where name.hasPrefix(Self.partialPrefix) { removeLeftover(directory.appending(path: name)) }
    }

    private func names(in directory: URL) -> [String] {
        do { return try fileManager.contentsOfDirectory(atPath: directory.path) } catch {
            return [] // failure-handled: a folder that cannot be read has no backups to offer, and writing into it reports the real problem
        }
    }

    /// A leftover that cannot be removed is never listed as a backup and is retried by the next run.
    private func removeLeftover(_ url: URL) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        do { try fileManager.removeItem(at: url) } catch {
            return // failure-handled: a .partial folder is ignored by every reader and removed next time
        }
    }
}
