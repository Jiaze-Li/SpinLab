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
    private(set) var notice = ""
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

    /// A successful copy is direct evidence for this process even when the root has no stored ID.
    /// Never infer this association from a pre-existing manifest.
    struct Receipt: Sendable, Equatable {
        let snapshot: URL
        let device: dev_t
        let inode: ino_t
        let digest: String

        init?(root: URL, snapshot: URL) {
            var info = stat()
            let manifest = snapshot.appending(path: V2BackupManifest.fileName)
            guard stat(root.path, &info) == 0,
                  let id = try? LibraryV2BackupService.libraryID(rootURL: root) ?? "",
                  id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let digest = try? V2BackupTree.sha256Hex(of: manifest) else { return nil }
            self.snapshot = snapshot
            device = info.st_dev
            inode = info.st_ino
            self.digest = digest
        }
    }

    enum Outcome: Sendable, Equatable {
        case created, unchanged, frozen(URL), unchangedFrozen(URL)
        case copiedWithoutID(Receipt)
    }

    private static let syncLock = NSLock()

    func sync(rootURL: URL, backupDirectory: URL) throws -> Outcome {
        Self.syncLock.lock()
        defer { Self.syncLock.unlock() }
        if let freeze = try freeze ?? BackupFreeze.installed(in: backupDirectory) {
            return try syncFrozen(root: rootURL, directory: backupDirectory, client: freeze)
        }
        let previous = latestSnapshot(root: rootURL, in: backupDirectory)
        let saved = try createBackup(rootURL: rootURL, backupDirectory: backupDirectory, comparing: previous)
        if saved == previous { return .unchanged }
        if let receipt = Receipt(root: rootURL, snapshot: saved) { return .copiedWithoutID(receipt) }
        return .created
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

        Self.runLock.lock()
        defer { Self.runLock.unlock() }
        // Before the folder is made: a refused backup must not create it.
        try requireSpace(rootURL: rootURL, backupDirectory: backupDirectory)
        try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let stamp = uniqueStamp(in: backupDirectory)
        let finalURL = backupDirectory.appending(path: Self.snapshotPrefix + stamp, directoryHint: .isDirectory)
        let partialURL = backupDirectory.appending(path: Self.partialPrefix + stamp, directoryHint: .isDirectory)
        // Exclusive creation must succeed before cleanup is allowed, even with another process racing us.
        try fileManager.createDirectory(at: partialURL, withIntermediateDirectories: false)
        var owned = stat()
        guard lstat(partialURL.path, &owned) == 0, owned.st_mode & S_IFMT == S_IFDIR else {
            throw V2BackupError.incomplete("Cannot identify temporary backup folder")
        }
        func stillOwned() -> Bool {
            var current = stat()
            return lstat(partialURL.path, &current) == 0 && current.st_dev == owned.st_dev && current.st_ino == owned.st_ino
        }
        do {
            // Imports and saves wait only for the copy, not for the checks after it.
            try LibraryAssetService.commitLock.withLock { try copyFiles(rootURL: rootURL, into: partialURL) }
            let manifest = try buildManifest(rootURL: rootURL, snapshotURL: partialURL)
            try AtomicFileWriter.writeInExistingDirectory(
                LibraryJSON.encoder(.manifest).encode(manifest), to: partialURL.appending(path: V2BackupManifest.fileName)
            )
            try V2BackupTree.flushAll(root: partialURL, fileManager: fileManager)
            try verifyTree(root: partialURL, manifest: manifest, allowedExtra: [V2BackupManifest.fileName])
            let verified = previous.flatMap { try? verifyBackup(at: $0) }
            guard stillOwned() else { throw V2BackupError.incomplete("Temporary backup folder changed") }
            if let previous, let verified, manifest.sameContents(as: verified) {
                try fileManager.removeItem(at: partialURL)
                return previous
            }
            try fileManager.moveItem(at: partialURL, to: finalURL)
        } catch {
            if stillOwned() { removeLeftover(partialURL) }
            throw error
        }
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
        notice = names.contains { $0.hasPrefix(Self.partialPrefix) }
            ? " Found .partial- items in the backup folder. They were left untouched." : ""
        let frozen = names.filter { $0.hasPrefix(FrozenSnapshot.prefix) && FrozenSnapshot.stamp(of: $0) != nil }
        if !frozen.isEmpty {
            return frozen.sorted(by: >).map { backupDirectory.appending(path: $0, directoryHint: .notDirectory) }
        }
        var missingManifest = false
        return names.filter { $0.hasPrefix(Self.snapshotPrefix) }
            .sorted(by: >)
            .map { backupDirectory.appending(path: $0, directoryHint: .isDirectory) }
            .filter { url in
                guard fileManager.fileExists(atPath: url.appending(path: V2BackupManifest.fileName).path) else {
                    if !missingManifest { notice += " Missing backup manifest in " + url.lastPathComponent + "." }
                    missingManifest = true
                    return false
                }
                return true
            }
    }

    /// Find this Library's newest ordinary snapshot without reading the measurement payloads on each hourly look.
    func latestSnapshot(root: URL, in directory: URL, receipt: Receipt? = nil) -> URL? {
        let snapshots = listBackups(in: directory)
        if let first = snapshots.first, first.lastPathComponent.hasPrefix(FrozenSnapshot.prefix) { return first }
        guard let id = try? Self.libraryID(rootURL: root), !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Only the just-created version for this exact physical root can count without an ID.
            guard let receipt,
                  LibraryWriteLease.canonicalPath(of: receipt.snapshot.deletingLastPathComponent()) == LibraryWriteLease.canonicalPath(of: directory),
                  let current = Receipt(root: root, snapshot: receipt.snapshot),
                  current.device == receipt.device, current.inode == receipt.inode else { return nil }
            guard current.digest == receipt.digest else {
                notice += " Backup manifest changed in " + receipt.snapshot.lastPathComponent + "."
                return nil
            }
            return receipt.snapshot
        }
        var reportedFailure = false
        for url in snapshots {
            do {
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                    throw V2BackupError.incomplete("Invalid snapshot directory")
                }
                try FrozenSnapshot.localFile(url.appending(path: V2BackupManifest.fileName))
                let manifest = try readManifest(at: url)
                guard manifest.libraryId == id else { continue }
                try FrozenSnapshot.validate(manifest)
                let identity = "_spinlab/library_identity.json"
                try FrozenSnapshot.localFile(url.appending(path: identity))
                guard Self.date(of: url) != nil, try Self.libraryID(rootURL: url) == id,
                      try V2BackupTree.sha256Hex(of: url.appending(path: identity)) == manifest.files.first(where: { $0.path == identity })?.sha256
                else { throw V2BackupError.incomplete("Invalid snapshot identity or date") }
                return url
            } catch {
                if !reportedFailure {
                    notice += " Ignored an invalid backup manifest in " + url.lastPathComponent + ". " + error.localizedDescription
                    reportedFailure = true
                }
            }
        }
        return nil
    }

    private func names(in directory: URL) -> [String] {
        do { return try fileManager.contentsOfDirectory(atPath: directory.path) } catch {
            return [] // failure-handled: a folder that cannot be read has no backups to offer, and writing into it reports the real problem
        }
    }

    /// A leftover that cannot be removed is never listed as a backup and is left for the owner.
    private func removeLeftover(_ url: URL) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        do { try fileManager.removeItem(at: url) } catch {
            return // failure-handled: a .partial folder is ignored by every reader and reported on the next check
        }
    }
}
