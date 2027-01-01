import Foundation

/// The files the Inbox page discards for one dropped folder (#655).
struct InboxPageDiscardGroup: Equatable, Identifiable {
    var root: URL
    var files: [InboxAgentPreview.FileEntry]

    var id: String { root.standardizedFileURL.path }

    /// The files by the paths the page's own folder scan reports them under, so they can be left out of the import.
    var importPaths: Set<String> {
        Set(files.map { root.appending(path: $0.path, directoryHint: .notDirectory).standardizedFileURL.path })
    }
}

/// Plans the discards of dropped folders and files with the agent CLI's own scan (`InboxAgentMeasurementScanner`), so the page
/// and the CLI decide the same for the same folder: empty measurements and stray logs (specs/01), nothing at all for a
/// folder inside the personal archive.
struct InboxPageDiscardPlanner {
    var scanner = InboxAgentMeasurementScanner()

    func plan(
        folders: [URL],  // dropped folders and files
        supportedExtensions: Set<String>,
        ignoredExtensions: Set<String>,
        archiveRoots: [String: URL],
        onGroup: (String, [String]) -> Void = { _, _ in }
    ) -> [InboxPageDiscardGroup] {
        var groups: [InboxPageDiscardGroup] = []
        func add(_ group: InboxPageDiscardGroup?) {
            guard let group else { return }
            if let index = groups.firstIndex(where: { $0.id == group.id }) {
                groups[index].files += group.files.filter { file in !groups[index].files.contains { $0.path == file.path } }
            } else {
                groups.append(group)
            }
        }
        for url in folders {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            add(isDirectory.boolValue
                ? planned(root: url, only: nil, supportedExtensions, ignoredExtensions, archiveRoots, onGroup)
                : planned(root: InboxAgentMeasurementScanner.runFolder(of: url), only: url, supportedExtensions, ignoredExtensions, archiveRoots, onGroup))
        }
        return groups
    }

    /// The discards under `root`; for a file dropped on its own (`only`), just that file, decided per measurement from
    /// its run folder.
    private func planned(
        root: URL, only: URL?, _ supportedExtensions: Set<String>, _ ignoredExtensions: Set<String>, _ archiveRoots: [String: URL],
        _ onGroup: (String, [String]) -> Void
    ) -> InboxPageDiscardGroup? {
        let router = InboxAgentArchiveRouter(
            inputRoot: root, explicit: nil, libraryRoot: nil, byPrefix: archiveRoots, probe: scanner.probe
        )
        let scan = scanner.scan(
            inputRoot: root, supportedExtensions: supportedExtensions, ignoredExtensions: ignoredExtensions,
            discardsEmpty: !router.inputIsInsideArchive, shallow: only != nil
        )
        // A single file drop never authorizes copying its neighbours.
        if only == nil {
            for measurement in scan.measurements where measurement.analysisInput.discard == nil && measurement.files.count > 1 {
                let input = measurement.analysisInput.url
                let folder = InboxAgentMeasurementScanner.runFolder(of: input)
                let companions = measurement.files.filter { $0.role != "analysisInput" }.map {
                    InboxAgentMeasurementScanner.relativePath(of: $0.url, root: folder)
                }
                onGroup(input.resolvingSymlinksInPath().path, companions)
            }
        }
        var discarded = scan.discardedFiles
        if let only {
            let target = only.standardizedFileURL.resolvingSymlinksInPath().path
            discarded = discarded.filter { $0.url.standardizedFileURL.resolvingSymlinksInPath().path == target }
        }
        let files = discarded.map(\.plannedEntry)
        return files.isEmpty ? nil : InboxPageDiscardGroup(root: root, files: files)
    }

    /// Moves the planned files to the Trash, each only if it still has the planned bytes. Returns the groups that still
    /// hold files to retry (a failed move) and a one-line summary.
    static func trash(
        _ groups: [InboxPageDiscardGroup], trash: @escaping (URL) throws -> Void
    ) -> (remaining: [InboxPageDiscardGroup], summary: String) {
        var remaining: [InboxPageDiscardGroup] = []
        var moved = 0, kept = 0, failed = 0
        for group in groups {
            let result = InboxAgentDiscardRunner(inputRoot: group.root, trash: trash).run(group.files)
            moved += result.movedToTrash
            kept += result.kept
            failed += result.failed
            let retry = Set(result.files.filter { $0.outcome == "failed" }.map { $0.path })
            let left = group.files.filter { retry.contains($0.path) }
            if !left.isEmpty { remaining.append(InboxPageDiscardGroup(root: group.root, files: left)) }
        }
        var parts = ["\(moved) discarded file(s) moved to the Trash."]
        if kept > 0 { parts.append("\(kept) changed since they were planned and were kept.") }
        if failed > 0 { parts.append("\(failed) could not be moved; try again.") }
        return (remaining, parts.joined(separator: " "))
    }

    static func reasonText(_ reason: String?) -> String {
        switch reason {
        case "emptyMeasurement": return "Empty measurement (no data)"
        case "strayLog": return "Stray log (no measurement in its folder)"
        default: return "Not kept"
        }
    }
}
