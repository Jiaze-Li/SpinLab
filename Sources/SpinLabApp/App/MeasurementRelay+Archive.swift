// Discover additions without replaying historical measurements or changing anything in the archive.
import Foundation
import SpinLabCore

extension MeasurementRelay {
    struct ArchiveEntry: Codable, Equatable {
        var signature: String
        /// Only historical paths lack a batch. Retain the outcome of each subsequent attempt.
        var pending: Batch?
        var warning: String?
    }

    struct ArchiveSnapshot: Sendable {
        var root: URL
        var files: [(url: URL, path: String, signature: String?)]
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
            let files = try scan.otherFiles.map { input -> (URL, String, String?) in
                guard input.state == .local else { return (input.url, input.relativePath, nil) }
                let modified = try input.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let signature = "\(input.bytes ?? -1)|\(modified?.timeIntervalSince1970 ?? 0)"
                return (input.url, input.relativePath, signature)
            }
            snapshots.append(ArchiveSnapshot(root: root, files: files))
        }
        return (snapshots, lines)
    }

    @MainActor
    func processArchives(_ snapshots: [ArchiveSnapshot], libraryRoot: URL, now: Date) throws -> [String] {
        var lines: [String] = []
        let library = InboxAgentArchivePlanner.canonical(libraryRoot)
        for snapshot in snapshots {
            let root = snapshot.root
            let key = AssetHashing.sha256Hex(Data((library.path + "\u{0}" + root.path).utf8))
            let previous = try store.load().archives?[key]
            var entries = previous ?? [:]
            var groupedFolder: URL?
            var candidates = Set<String>()
            var companions = Set<String>()
            var rules = ""
            var seen = Set<String>()
            for input in snapshot.files {
                let path = input.path
                seen.insert(path)
                guard let signature = input.signature else {
                    if previous == nil { entries[path] = ArchiveEntry(signature: "") }
                    continue
                }
                guard var entry = entries[path] else {
                    entries[path] = ArchiveEntry(signature: signature, pending: previous == nil ? nil :
                        Batch(signature: signature, seenAt: now, state: "settling"))
                    continue
                }
                if entry.signature.isEmpty { entry.signature = signature }
                if entry.signature != signature {
                    if entry.pending?.state == "settling" {
                        entry = ArchiveEntry(signature: signature, pending: Batch(signature: signature, seenAt: now, state: "settling"))
                    } else {
                        if entry.warning == nil { lines.append("Archive file changed: " + path) }
                        entry.warning = "changed"
                    }
                }
                entries[path] = entry
                guard entry.warning == nil, let pending = entry.pending, Self.isDue(pending, now: now) else { continue }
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
                entry.pending = attempt
                entries[path] = entry
                if attempt.state != pending.state || attempt.problems != pending.problems { lines.append(attempt.line(path)) }
            }
            for path in Set(entries.keys).subtracting(seen) where entries[path]?.warning == nil {
                entries[path]?.warning = "missing"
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
}
