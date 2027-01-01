// Discover additions without replaying historical measurements or changing anything in the archive.
import Foundation
import SpinLabCore

extension MeasurementRelay {
    struct ArchiveEntry: Codable, Equatable {
        var signature: String
        /// Historical and completed files have no pending work.
        var pending: Batch?
        var warning: String?
    }

    func scanArchives(libraryRoot: URL, roots: [String: URL], now: Date) throws -> [String] {
        var lines: [String] = []
        let library = InboxAgentArchivePlanner.canonical(libraryRoot)
        for root in Set(roots.values.map(InboxAgentArchivePlanner.canonical)) {
            guard !InboxAgentArchivePlanner.isInside(root, of: library),
                  !InboxAgentArchivePlanner.isInside(library, of: root),
                  FileManager.default.isReadableFile(atPath: root.path) else {
                lines.append("Archive unavailable or overlaps the Library: \(root.lastPathComponent)")
                continue
            }
            let key = AssetHashing.sha256Hex(Data((library.path + "\u{0}" + root.path).utf8))
            let previous = try store.load().archives?[key]
            var entries = previous ?? [:]
            // Enumerate metadata only. The regular scanner pairs slim/full exports when a new file settles.
            let scan = InboxAgentMeasurementScanner().scan(inputRoot: root, supportedExtensions: [],
                                                            ignoredExtensions: [], discardsEmpty: false)
            var candidates: Set<String>?
            var rules = ""
            guard scan.unreadable.isEmpty else {
                lines.append("Archive scan incomplete: " + scan.unreadable.joined(separator: ", "))
                continue
            }
            var seen = Set<String>()
            for input in scan.otherFiles {
                let path = input.relativePath
                seen.insert(path)
                guard input.state == .local else {
                    if previous == nil { entries[path] = ArchiveEntry(signature: "") }
                    continue
                }
                let modified = try input.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let signature = "\(input.bytes ?? -1)|\(modified?.timeIntervalSince1970 ?? 0)"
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
                if candidates == nil {
                    rules = configureRules()
                    let service = makeService()
                    let grouped = service.scanner.scan(inputRoot: root, supportedExtensions: service.importPipeline.supportedFileExtensions,
                        ignoredExtensions: service.importPipeline.ignoredFileExtensions, discardsEmpty: false)
                    guard grouped.unreadable.isEmpty else { throw AppError.state("Could not group all archive files.") }
                    candidates = Set(grouped.measurements.map { $0.analysisInput.relativePath })
                }
                guard candidates?.contains(path) == true else {
                    entries[path]?.pending = nil
                    continue
                }
                let request = InboxAgentPreviewService.Request(inputRoot: root, libraryRoot: libraryRoot, archiveRoot: root,
                    answers: pending.answers, rulesBook: rules, archiveInput: path)
                var batch = Batch(signature: signature, seenAt: pending.seenAt, state: "stopped", answers: pending.answers, triedAt: now)
                do { try steps(request, libraryRoot: libraryRoot, batch: &batch) }
                catch { batch.problems.append(error.localizedDescription) }
                if batch.state != pending.state || batch.problems != pending.problems { lines.append(batch.line(path)) }
                entries[path]?.pending = batch.state == "done" ? nil : batch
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
