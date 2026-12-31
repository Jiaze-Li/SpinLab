import CryptoKit
import Darwin
import Foundation
import SQLite3

// MARK: - WP0 — low-level pieces of a snapshot: SQLite online backup, tree fingerprint, hashing

enum V2BackupSQLite {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Copies the database with SQLite's online backup API, which reads one consistent state even
    /// while another connection has uncheckpointed commits in the `-wal` file. The copy is a single
    /// self-contained file (journal mode switched to DELETE), never a bare file copy.
    static func onlineBackup(from source: URL, to destination: URL) throws {
        var sourceHandle: OpaquePointer?
        guard sqlite3_open_v2(source.path, &sourceHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let sourceHandle else {
            let message = sourceHandle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let sourceHandle { sqlite3_close(sourceHandle) }
            throw Failure(message: "cannot open the asset database: \(message)")
        }
        defer { sqlite3_close(sourceHandle) }
        sqlite3_busy_timeout(sourceHandle, 5000)

        var openedTarget: OpaquePointer?
        guard sqlite3_open_v2(destination.path, &openedTarget, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let targetHandle = openedTarget else {
            if let openedTarget { sqlite3_close(openedTarget) }
            throw Failure(message: "cannot create the database snapshot")
        }
        var targetOpen = true
        defer { if targetOpen { sqlite3_close(targetHandle) } }

        guard let backup = sqlite3_backup_init(targetHandle, "main", sourceHandle, "main") else {
            throw Failure(message: "cannot start the online backup: \(String(cString: sqlite3_errmsg(targetHandle)))")
        }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else {
            throw Failure(message: "the online backup stopped (\(step)/\(finish))")
        }
        sqlite3_close(targetHandle)
        targetOpen = false
        try normalizeJournalMode(of: destination)
        // Switching the mode can leave an empty shared-memory file behind; the snapshot is one file.
        for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: destination.path + suffix) {
            try FileManager.default.removeItem(atPath: destination.path + suffix)
        }
    }

    /// The copy keeps the source's "WAL" header; a fresh connection switches it to a self-contained file.
    private static func normalizeJournalMode(of url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw Failure(message: "cannot reopen the database snapshot")
        }
        defer { sqlite3_close(handle) }
        var errorMessage: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, "PRAGMA journal_mode = DELETE;", nil, nil, &errorMessage) == SQLITE_OK else {
            let text = errorMessage.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errorMessage)
            throw Failure(message: "cannot finalize the database snapshot: \(text)")
        }
    }

    /// Runs a query that only reads; every column comes back as text (`nil` for NULL). Opened for writing all the
    /// same, because SQLite cannot open a Library's database read-only while its `-wal` side files are absent.
    static func query(at url: URL, sql: String) throws -> [[String?]] {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw Failure(message: "cannot open the asset database")
        }
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 5000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure(message: String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        var rows: [[String?]] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) }
            })
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw Failure(message: String(cString: sqlite3_errmsg(handle))) }
        return rows
    }
}

enum V2BackupTree {
    /// Top-level folders a snapshot carries.
    static let rootFolders = ["records", "storage", "index", "_spinlab"]

    /// The database trio and the writer's side file are covered by the online backup, not copied or compared.
    static func isDatabaseFile(_ relativePath: String) -> Bool {
        guard relativePath.hasPrefix("_spinlab/") else { return false }
        let name = (relativePath as NSString).lastPathComponent
        return name == "library.sqlite" || name == "library.sqlite-wal" || name == "library.sqlite-shm"
            || name == "library.sqlite-journal" || name.hasPrefix(".library.sqlite.init-")
    }

    /// Raw-value pictures and curves are drawn again from the measurements (`raw-plots draw`), so a snapshot leaves them out.
    static func isIgnored(_ relativePath: String) -> Bool {
        (relativePath as NSString).lastPathComponent == ".DS_Store"
            || RawPlotStore.derivedPaths.contains { relativePath == $0 || relativePath.hasPrefix($0 + "/") }
    }

    struct Listing {
        var files: [String: (size: Int, modified: Double)] = [:]
        var directories: Set<String> = []
    }

    /// Every regular file and folder below the snapshot folders of `root`, relative to `root`.
    static func list(root: URL, fileManager: FileManager, includeDatabaseFiles: Bool) throws -> Listing {
        var listing = Listing()
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        for folder in rootFolders {
            let folderURL = root.appending(path: folder, directoryHint: .isDirectory)
            var top = stat()
            if lstat(folderURL.path, &top) != 0 {
                if errno == ENOENT { continue }
                throw V2BackupError.incomplete("Cannot inspect " + folder)
            }
            guard top.st_mode & S_IFMT == S_IFDIR else { throw V2BackupError.incomplete("Invalid folder " + folder) }
            listing.directories.insert(folder)
            var scanError: Error?
            guard let enumerator = fileManager.enumerator(
                at: folderURL.resolvingSymlinksInPath(),
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [], errorHandler: { _, error in scanError = error; return false }
            ) else { throw V2BackupSQLite.Failure(message: "cannot read \(folder)/") }
            for case let url as URL in enumerator {
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(rootPath + "/") else { throw V2BackupError.incomplete("Path outside the snapshot") }
                let relative = String(path.dropFirst(rootPath.count + 1))
                if isIgnored(relative) { continue }
                var item = stat()
                guard lstat(path, &item) == 0, item.st_flags & UInt32(SF_DATALESS) == 0,
                      item.st_mode & S_IFMT == S_IFDIR || (item.st_mode & S_IFMT == S_IFREG && item.st_nlink == 1)
                else { throw V2BackupError.incomplete("Linked, unavailable or unsupported file: " + relative) }
                if !includeDatabaseFiles, isDatabaseFile(relative) { continue }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                if values.isDirectory == true {
                    listing.directories.insert(relative)
                } else if values.isRegularFile == true {
                    listing.files[relative] = (values.fileSize ?? 0, values.contentModificationDate?.timeIntervalSince1970 ?? 0)
                }
            }
            if let scanError { throw scanError }
        }
        return listing
    }

    /// (relative path, size, mtime) of everything except the database trio: used before and after a
    /// copy to see whether anything moved underneath it.
    static func fingerprint(root: URL, fileManager: FileManager) throws -> String {
        fingerprint(of: try list(root: root, fileManager: fileManager, includeDatabaseFiles: false))
    }

    static func fingerprint(of listing: Listing) -> String {
        let lines = listing.files.keys.sorted().map { key -> String in
            let entry = listing.files[key]!
            return "\(key)|\(entry.size)|\(entry.modified)"
        } + listing.directories.sorted().map { "dir:\($0)" }
        return lines.joined(separator: "\n")
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func fsync(path: String) throws {
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { throw V2BackupSQLite.Failure(message: "cannot open \(path) to flush it") }
        defer { close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else { throw V2BackupSQLite.Failure(message: "cannot flush \(path)") }
    }

    /// Flushes every file and folder of a finished snapshot before it is checked and published.
    static func flushAll(root: URL, fileManager: FileManager) throws {
        guard let enumerator = fileManager.enumerator(atPath: root.path) else { return }
        var paths = [root.path]
        for case let relative as String in enumerator { paths.append(root.appending(path: relative).path) }
        for path in paths { try fsync(path: path) }
    }
}
