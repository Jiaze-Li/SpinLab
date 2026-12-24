import CryptoKit
import Foundation
import SpinLabCore

/// One value for the content the whole-site export reads: it changes when a file of the Library or the Rules Book
/// is written, added or removed, and stays the same otherwise. Built from paths, sizes and modification times, so
/// it is cheap enough to take every minute.
enum WebLibraryChangeStamp {
    /// Library folders the export does not read: raw files and figures (every change of theirs is also recorded in
    /// the asset database), logs, and research topics, which have their own publishing line.
    private static let skippedFolders: Set<String> = ["storage", "Logs", "records/research"]
    /// Written by the publish itself.
    private static let derivedFiles: Set<String> = ["index/\(GrowthProjection.fileName)"]

    static func current(libraryRoot: URL, rulesBook: URL? = RuleLoader.currentBookPaths?.configDirectoryURL) throws -> String {
        var hasher = SHA256()
        for line in try lines(of: libraryRoot, prefix: "library") { hasher.update(data: Data(line.utf8)) }
        if let rulesBook {
            for line in try lines(of: rulesBook, prefix: "rules") { hasher.update(data: Data(line.utf8)) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func lines(of folder: URL, prefix: String) throws -> [String] {
        let root = folder.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        var failure: Error?
        guard let files = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .producesRelativePathURLs],
            errorHandler: { _, error in failure = error; return false }
        ) else { throw AppError.state("Could not list \(folder.path).") }
        var lines: [String] = []
        for case let url as URL in files {
            let relative = url.relativePath
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: keys)
            } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
                continue // removed while listing: the next look sees the folder without it
            }
            if values.isDirectory == true {
                if skippedFolders.contains(relative) { files.skipDescendants() }
                continue
            }
            // SQLite's shared-memory file changes when the database is only read; an empty log holds no change.
            if relative.hasSuffix("-shm") || (relative.hasSuffix("-wal") && values.fileSize == 0) { continue }
            if derivedFiles.contains(relative) { continue }
            let modified = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            lines.append("\(prefix)/\(relative)\t\(values.fileSize ?? 0)\t\(modified)\n")
        }
        if let failure { throw failure }
        return lines.sorted()
    }
}
