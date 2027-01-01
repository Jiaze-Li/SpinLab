// Discover additions without replaying historical measurements or changing anything in the archive.
import Darwin
import Foundation
import SpinLabCore

extension MeasurementRelay {
    struct ArchiveEntry: Codable, Equatable {
        var signature: String
        /// Device and inode (`dev:ino`) so a moved historical file keeps its historical status without hashing contents.
        var fileID: String?
        /// SHA-256 of the bytes this archive path previously stored into the Library, to detect later changes safely.
        var storedSHA256: String?
        /// Only historical paths lack a batch. Retain the outcome of each subsequent attempt.
        var pending: Batch?
        var warning: String?
        var warningNotifiedAt: Date?
    }

    struct ArchiveSnapshot: Sendable {
        var root: URL
        var files: [(url: URL, path: String, signature: String?, fileID: String?)]
    }

    private static func fileIdentity(at url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }

    static func archiveSnapshots(libraryRoot: URL, roots: [String: URL]) throws -> ([ArchiveSnapshot], [String]) {
        var snapshots = [ArchiveSnapshot]()
        var lines: [String] = []
        let library = InboxAgentArchivePlanner.canonical(libraryRoot)
        for root in Set(roots.values.map(InboxAgentArchivePlanner.canonical)) {
            guard !InboxAgentArchivePlanner.isInside(root, of: library),
                  !InboxAgentArchivePlanner.isInside(library, of: root),
                  FileManager.default.isReadableFile(atPath: root.path) else {
                lines.append("Archive unavailable or overlaps the Library: \(root.lastPathComponent)")
                continue
            }
            // Enumerate metadata only. The regular scanner pairs slim/full exports when a new file settles.
            let scan = InboxAgentMeasurementScanner().scan(inputRoot: root, supportedExtensions: [],
                                                            ignoredExtensions: [], discardsStrayLogs: false)
            guard scan.unreadable.isEmpty else {
                lines.append("Archive scan incomplete: " + scan.unreadable.joined(separator: ", "))
                continue
            }
            let files = try scan.otherFiles.map { input -> (URL, String, String?, String?) in
                guard input.state == .local else { return (input.url, input.relativePath, nil, nil) }
                let modified = try input.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let signature = "\(input.bytes ?? -1)|\(modified?.timeIntervalSince1970 ?? 0)"
                return (input.url, input.relativePath, signature, fileIdentity(at: input.url))
            }
            snapshots.append(ArchiveSnapshot(root: root, files: files))
        }
        return (snapshots, lines)
    }

    @MainActor
    func processArchives(_ snapshots: [ArchiveSnapshot], libraryRoot: URL, now: Date) throws -> [String] {
        var lines: [String] = []
        let library = InboxAgentArchivePlanner.canonical(libraryRoot)
        // Fail closed for archive auto-import if the claim record is unreadable, without blocking Downloads or missing plots.
        let claimed: Set<String>
        do {
            claimed = try archiveClaims.claimedPaths(libraryRoot: libraryRoot)
        } catch {
            return ["Archive scan skipped: could not read archive intake claims (\(error.localizedDescription))."]
        }
        for snapshot in snapshots {
            let root = snapshot.root
            let key = AssetHashing.sha256Hex(Data((library.path + "\u{0}" + root.path).utf8))
            let previous = try store.load().archives?[key]
            var entries = previous ?? [:]
            var groupedFolder: URL?
            var candidates = Set<String>()
            var companions = Set<String>()
            var rules = ""
            let seen = Set(snapshot.files.map(\.path))
            for input in snapshot.files {
                let path = input.path
                let canonicalPath = InboxAgentArchivePlanner.canonical(input.url).path
                if claimed.contains(canonicalPath) { continue }
                guard let signature = input.signature else {
                    if previous == nil && entries[path] == nil { entries[path] = ArchiveEntry(signature: "") }
                    continue
                }
                guard var entry = entries[path] else {
                    if previous != nil,
                       let movedFrom = Self.matchingHistoricalPath(
                           in: entries, excluding: seen, signature: signature, fileID: input.fileID, newPath: path
                       ),
                       var moved = entries.removeValue(forKey: movedFrom) {
                        moved.signature = signature
                        moved.fileID = input.fileID ?? moved.fileID
                        if moved.warning == "missing" {
                            moved.warning = nil
                            moved.warningNotifiedAt = nil
                        }
                        entries[path] = moved
                        continue
                    }
                    // Per #1103, the first inventory (previous == nil) records existing files as historical
                    // (pending == nil) so history is never replayed; later scans start new files in "settling".
                    entries[path] = ArchiveEntry(
                        signature: signature,
                        fileID: input.fileID,
                        pending: previous == nil ? nil : Batch(signature: signature, seenAt: now, state: "settling")
                    )
                    continue
                }
                if entry.fileID == nil { entry.fileID = input.fileID }
                if entry.signature.isEmpty { entry.signature = signature }
                if entry.warning == "missing" {
                    entry.warning = nil
                    entry.warningNotifiedAt = nil
                    if entry.signature == signature, entry.pending?.state == "settling" {
                        entry.pending?.seenAt = now
                    }
                }
                if entry.signature != signature {
                    if entry.pending != nil {
                        entry = ArchiveEntry(
                            signature: signature,
                            fileID: input.fileID ?? entry.fileID,
                            storedSHA256: entry.storedSHA256,
                            pending: Batch(signature: signature, seenAt: now, state: "settling")
                        )
                    } else {
                        entry.signature = signature
                        if entry.warning != "changed" {
                            entry.warning = "changed"
                            entry.warningNotifiedAt = nil
                            lines.append("Archive file changed: " + path)
                        }
                    }
                }
                entries[path] = entry
                guard entry.warning == nil, let pending = entry.pending, Self.isDue(pending, now: now) else { continue }
                if let previousHash = entry.storedSHA256 {
                    let currentHash = try AssetHashing.sha256Hex(Data(contentsOf: input.url))
                    if currentHash != previousHash {
                        let reader = StoredSourceTableReader(service: LibraryAssetService(libraryStore: makeService().libraryStore))
                        let existing = try reader.verifiedSourceIDs(sha256: previousHash, rootURL: libraryRoot)
                        if !existing.isEmpty {
                            var attempt = Batch(
                                signature: signature,
                                seenAt: pending.seenAt,
                                state: "stopped",
                                checked: "archive",
                                problems: ["Archive file changed after its earlier content was already stored in the Library. Review it before replacing or importing a second copy."],
                                answers: pending.answers,
                                triedAt: now
                            )
                            if attempt.state == pending.state && attempt.problems == pending.problems {
                                attempt.notifiedAt = pending.notifiedAt
                            }
                            entry.pending = attempt
                            entry.warning = "changed"
                            entries[path] = entry
                            if attempt.state != pending.state || attempt.problems != pending.problems {
                                lines.append(attempt.line(path))
                            }
                            continue
                        }
                    }
                }
                let folder = InboxAgentMeasurementScanner.runFolder(of: input.url)
                guard InboxAgentArchivePlanner.isInside(folder, of: root) else {
                    throw AppError.state("The measurement folder is outside the archive.")
                }
                let relative = InboxAgentMeasurementScanner.relativePath(of: input.url, root: folder)
                if groupedFolder != folder {
                    if groupedFolder == nil { rules = configureRules() }
                    let service = makeService()
                    let grouped = service.scanner.scan(inputRoot: folder, supportedExtensions: service.importPipeline.supportedFileExtensions,
                        ignoredExtensions: service.importPipeline.ignoredFileExtensions, discardsStrayLogs: false, shallow: true)
                    guard grouped.unreadable.isEmpty else { throw AppError.state("Could not group all archive files.") }
                    candidates = Set(grouped.measurements.map { $0.analysisInput.relativePath })
                    companions = Set(grouped.measurements.flatMap(\.files).map(\.relativePath))
                    groupedFolder = folder
                }
                // Keep every outcome in the inventory. The next scan uses the same isDue retry
                // policy as Downloads, including failures and files that have no owner yet.
                var attempt = Batch(signature: signature, seenAt: pending.seenAt, state: "stopped",
                                    answers: pending.answers, triedAt: now)
                if candidates.contains(relative) {
                    let request = InboxAgentPreviewService.Request(inputRoot: folder, libraryRoot: libraryRoot, archiveRoot: folder,
                        answers: pending.answers, rulesBook: rules, archiveInput: relative)
                    do { try steps(request, libraryRoot: libraryRoot, batch: &attempt) }
                    catch { attempt.problems.append(error.localizedDescription) }
                } else if companions.contains(relative) {
                    attempt.state = "done"
                    attempt.checked = "companion"
                } else {
                    attempt.problems = ["No measurement claims this archive file. Check its name or the import rules."]
                }
                if attempt.state == pending.state && attempt.problems == pending.problems {
                    attempt.notifiedAt = pending.notifiedAt
                }
                if attempt.state == "done", attempt.checked != "companion",
                   (attempt.stored > 0 || attempt.alreadyStored > 0) {
                    entry.storedSHA256 = try? AssetHashing.sha256Hex(Data(contentsOf: input.url))
                }
                entry.pending = attempt
                entries[path] = entry
                if attempt.state != pending.state || attempt.problems != pending.problems { lines.append(attempt.line(path)) }
            }
            for path in Set(entries.keys).subtracting(seen) where entries[path]?.warning != "missing" {
                entries[path]?.warning = "missing"
                entries[path]?.warningNotifiedAt = nil
                lines.append("Archive file missing: " + path)
            }
            if previous != entries {
                try store.mutate { record in
                    if record.archives == nil { record.archives = [:] }
                    record.archives?[key] = entries
                }
            }
        }
        return lines
    }

    private static func matchingHistoricalPath(
        in entries: [String: ArchiveEntry],
        excluding seen: Set<String>,
        signature: String,
        fileID: String?,
        newPath: String
    ) -> String? {
        let missingHistorical = entries.keys.sorted().filter {
            !seen.contains($0) && entries[$0]?.pending == nil
        }
        if let fileID {
            let idMatches = missingHistorical.filter { entries[$0]?.fileID == fileID }
            if idMatches.count == 1 { return idMatches[0] }
        }
        let fileName = URL(fileURLWithPath: newPath).lastPathComponent
        let fallbackMatches = missingHistorical.filter {
            guard let candidate = entries[$0] else { return false }
            return !signature.isEmpty
                && candidate.signature == signature
                && URL(fileURLWithPath: $0).lastPathComponent == fileName
        }
        return fallbackMatches.count == 1 ? fallbackMatches[0] : nil
    }
}
