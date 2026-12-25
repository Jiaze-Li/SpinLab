import CryptoKit
import Foundation
import SpinLabCore

/// One value for the content the whole-site export reads: it changes when a file of the Library or the Rules Book
/// is written, added or removed, and stays the same otherwise. Built from paths, sizes and modification times, so
/// it is cheap enough to take every minute.
enum WebLibraryChangeStamp {
    /// Library folders the export does not read: raw files and figures (every change of theirs is also recorded in
    /// the asset database), logs, research topics, which have their own publishing line, the Research Plan,
    /// which is never exported, and the raw-value pictures and curves (every change of theirs is also in their records).
    private static let skippedFolders: Set<String> = Set(["storage", "Logs", "records/research", "records/research-plan"] + RawPlotStore.derivedPaths)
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
            if relative == PhoneOpsJournal.relativePath, let entries = journalWithoutPlanEdits(libraryRoot: folder) {
                lines += entries.map { "\(prefix)/\(relative)\t\($0)\n" }
                continue
            }
            let modified = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            lines.append("\(prefix)/\(relative)\t\(values.fileSize ?? 0)\t\(modified)\n")
        }
        if let failure { throw failure }
        return lines.sorted()
    }

    /// Every phone operation leaves a line in the journal, a plan edit too, and that one changes nothing on the site.
    /// nil when the journal cannot be read: then the file itself counts, like any other.
    private static func journalWithoutPlanEdits(libraryRoot: URL) -> [String]? {
        guard let journal = try? PhoneOpsJournal.load(rootURL: libraryRoot) else { return nil }
        return journal.entries.values.filter { $0.kind != PhoneSamplePickup.researchPlanKind }
            .map { [$0.operationId, $0.status, $0.recordedAt, $0.cloudAckedAt ?? ""].joined(separator: "\t") }
    }
}
