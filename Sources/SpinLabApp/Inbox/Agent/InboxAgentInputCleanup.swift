import Foundation

/// Deleting input files once they are safe elsewhere (#563). The personal archive is never changed:
/// only files of the input folder are removed, and only after the archive and the Library are checked again.
enum InboxAgentInputCleanup {
    /// What a cleaning run would do with every input file, from the plan alone. The checks of the run itself
    /// (archive bytes, Source in the Library) come on top of this at run time.
    static func plan(
        measurements: [InboxAgentPreview.Measurement], otherFiles: [InboxAgentPreview.FileEntry], unplaced: [String: String],
        unreadable: [String] = [], measurementArchive: (InboxAgentPreview.Measurement) -> InboxAgentArchivePlanner,
        otherArchive: InboxAgentArchivePlanner
    ) -> [InboxAgentPreview.CleanupEntry] {
        var entries: [InboxAgentPreview.CleanupEntry] = []
        func keep(_ file: InboxAgentPreview.FileEntry, _ reason: String) {
            entries.append(.init(path: file.path, action: "keep", reason: reason))
        }
        func decide(_ file: InboxAgentPreview.FileEntry, archivePlan: String, archive: InboxAgentArchivePlanner) {
            // #638: a discarded file is neither archived nor cleaned; the confirmed run moves it to the Trash.
            if let reason = file.discard { return entries.append(.init(path: file.path, action: "discard", reason: reason)) }
            if archive.state != "given" { return keep(file, "There is no separate personal archive to hold a copy.") }
            if let reason = unplaced[file.path] { return keep(file, reason) }
            guard ["copy", "alreadyArchived", "copySkippingConflicts"].contains(archivePlan) else {
                return keep(file, "Its archive copy is not planned (\(archivePlan)).")
            }
            guard file.state == "local", file.sha256 != nil else { return keep(file, "The file is not on this Mac or cannot be read.") }
            if archive.outcome(for: file) == .conflict { return keep(file, "The archive holds a different file of this name.") }
            entries.append(.init(path: file.path, action: "clean", reason: nil))
        }
        for measurement in measurements {
            switch InboxAgentPreviewService.decision(of: measurement) {
            case "apply", "archiveOnly":
                let archive = measurementArchive(measurement)
                measurement.files.forEach { decide($0, archivePlan: measurement.personalArchive.plan, archive: archive) }
            case "discard":
                measurement.files.forEach { decide($0, archivePlan: "discard", archive: measurementArchive(measurement)) }
            case "skip":
                measurement.files.forEach { keep($0, "Skipped by an answer.") }
            default:
                measurement.files.forEach { keep($0, "It waits for an answer or for the file itself.") }
            }
        }
        otherFiles.forEach { decide($0, archivePlan: otherArchive.state == "given" ? "copy" : "noArchiveRoot", archive: otherArchive) }
        for path in unreadable {
            entries.append(.init(path: path, action: "keep", reason: "It cannot be read, so what it holds is not known. It and the folders above it are kept."))
        }
        return entries.sorted { $0.path < $1.path }
    }

    /// Call immediately before each removal. A previous removal may have changed the next file.
    static func verifiedInput(_ path: String, in root: URL, sha256: String) -> URL? {
        let url = root.appending(path: path, directoryHint: .notDirectory)
        guard InboxAgentArchivePlanner.isInside(url.deletingLastPathComponent(), of: root),
              let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType, type == .typeRegular,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), AssetHashing.sha256Hex(data) == sha256 else { return nil }
        return url
    }

    /// Runs the cleaning of a confirmed run, after its archive and Library steps.
    struct Runner {
        let inputRoot: URL
        /// The archive writer of each input path (its measurement's folder, or the other files' folder).
        let writers: [String: InboxAgentArchiveWriter]
        let remove: (URL) throws -> Void
        /// The one-step run (#601) moves a checked file to the Trash through `remove` instead of deleting it; the
        /// result then says "movedToTrash".
        let movesToTrash: Bool

        /// `alsoEmptied`: input paths the discard step moved to the Trash, whose folders may be empty now.
        func run(plan: InboxAgentPreview, result: InboxAgentApplyResult, alsoEmptied: [String] = []) -> InboxAgentApplyResult.Cleanup {
            var cleanup = InboxAgentApplyResult.Cleanup(requested: true, files: [])
            let byPath = Dictionary((plan.measurements.flatMap(\.files) + plan.otherFiles).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            var ownerOf: [String: InboxAgentApplyResult.Measurement] = [:]
            for measurement in result.measurements { for file in measurement.archive.files { ownerOf[file.path] = measurement } }
            let archived = Dictionary(
                (result.measurements.flatMap(\.archive.files) + result.otherFiles).map { ($0.path, $0.outcome) }, uniquingKeysWith: { a, _ in a }
            )
            func record(_ path: String, _ outcome: String, _ reason: String?) {
                cleanup.files.append(.init(path: path, outcome: outcome, reason: reason))
                switch outcome {
                case "deleted": cleanup.deleted += 1
                case "movedToTrash": cleanup.movedToTrash += 1
                case "failed": cleanup.failed += 1
                default: cleanup.kept += 1
                }
            }
            for entry in plan.inputCleanup {
                if entry.action == "discard" { continue }
                guard entry.action == "clean" else { record(entry.path, "kept", entry.reason); continue }
                guard let file = byPath[entry.path], let sha = file.sha256 else { record(entry.path, "kept", "The plan holds no bytes for it."); continue }
                guard ["added", "alreadyPresent"].contains(archived[entry.path] ?? "") else {
                    record(entry.path, "kept", "It was not added to the archive in this run."); continue
                }
                if let owner = ownerOf[entry.path], owner.decision == "apply",
                   !(["stored", "alreadyStored"].contains(owner.library.source) && !owner.library.sourceIDs.isEmpty) {
                    record(entry.path, "kept", "Its Source is not in the Library yet."); continue
                }
                guard let writer = writers[entry.path], writer.holdsSameBytes(at: file.archivedAs, sha256: sha) else {
                    record(entry.path, "kept", "The archive does not hold the same bytes at \(file.archivedAs)."); continue
                }
                guard let url = verifiedInput(file.path, in: inputRoot, sha256: sha) else {
                    record(entry.path, "kept", "The input file changed or cannot be read."); continue
                }
                do {
                    try remove(url)
                    record(entry.path, movesToTrash ? "movedToTrash" : "deleted", nil)
                } catch {
                    record(entry.path, "failed", error.localizedDescription)
                }
            }
            let deleted = cleanup.files.filter { ["deleted", "movedToTrash"].contains($0.outcome) }.map(\.path)
            cleanup.removedFolders = InboxAgentEmptyInputFolders(inputRoot: inputRoot).removeEmptied(after: deleted + alsoEmptied, unreadable: plan.unreadable)
            return cleanup
        }
    }
}
