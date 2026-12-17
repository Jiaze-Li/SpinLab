import Foundation

/// Where a measurement's files would go in the researcher's personal archive, and whether that is
/// possible without touching anything already there (#528: add only, never overwrite or delete).
/// It only looks: it lists, reads and hashes, and creates nothing.
///
/// The default destination keeps the input folder's own layout under the archive root, so each
/// instrument run folder and its companion files stay together with their original names.
struct InboxAgentArchivePlanner {
    static let rootQuestionID = "archive-root"

    let inputRoot: URL
    let archiveRoot: URL?
    let probe: InboxAgentFileProbe

    init(inputRoot: URL, archiveRoot: URL?, probe: InboxAgentFileProbe) {
        self.inputRoot = Self.canonical(inputRoot)
        self.archiveRoot = archiveRoot.map(Self.canonical)
        self.probe = probe
    }

    /// "notGiven", "inputIsArchive" (the input folder is already inside the archive: reuse in place),
    /// "archiveInsideInput" (refused: the archive would collect itself) or "given".
    var state: String {
        guard let archiveRoot else { return "notGiven" }
        if Self.isInside(inputRoot, of: archiveRoot) { return "inputIsArchive" }
        if Self.isInside(archiveRoot, of: inputRoot) { return "archiveInsideInput" }
        return "given"
    }

    func plan(for files: [InboxAgentPreview.FileEntry], folder: String) -> InboxAgentPreview.ArchivePlan {
        guard let archiveRoot else { return .init(plan: "noArchiveRoot", destination: nil, detail: nil) }
        switch state {
        case "inputIsArchive":
            let runFolder = folder == "." ? inputRoot : inputRoot.appending(path: folder, directoryHint: .isDirectory)
            return .init(
                plan: "inputIsArchive", destination: InboxAgentMeasurementScanner.relativePath(of: runFolder, root: archiveRoot),
                detail: "These files are already in the personal archive. They stay where they are and are not copied again."
            )
        case "archiveInsideInput":
            return .init(plan: "blocked", destination: nil, detail: "The personal archive root is inside the input folder, so the archive would collect itself.")
        default:
            break
        }
        let outcomes = files.map(outcome(for:))
        let conflicts = zip(files, outcomes).filter { $0.1 == .conflict }.map { $0.0.archivedAs }
        if !conflicts.isEmpty {
            let names = conflicts.prefix(3).joined(separator: ", ") + (conflicts.count > 3 ? " and \(conflicts.count - 3) more" : "")
            return .init(plan: "conflict", destination: folder, detail: "\(conflicts.count) file(s) already exist in the archive with different or unverifiable content: \(names).")
        }
        if outcomes.allSatisfy({ $0 == .sameContent }) {
            return .init(plan: "alreadyArchived", destination: folder, detail: "Every file is already in the archive with the same content.")
        }
        let present = outcomes.filter { $0 == .sameContent }.count
        return .init(plan: "copy", destination: folder, detail: present > 0 ? "\(present) file(s) are already archived with the same content and are not copied again." : nil)
    }

    func conflicts(in files: [InboxAgentPreview.FileEntry]) -> [InboxAgentPreview.FileEntry] {
        guard archiveRoot != nil, state == "given" else { return [] }
        return files.filter { outcome(for: $0) == .conflict }
    }

    /// The real folders directly inside `relative` (an archive-root-relative path; "" is the root), hidden ones left out.
    func subfolders(at relative: String) -> [String] {
        guard let archiveRoot else { return [] }
        let folder = relative.isEmpty ? archiveRoot : archiveRoot.appending(path: relative, directoryHint: .isDirectory)
        guard Self.isInside(folder, of: archiveRoot),
              let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return [] }
        return urls.compactMap { url -> String? in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true, !url.lastPathComponent.hasPrefix(".") else { return nil }
            return url.lastPathComponent
        }.sorted()
    }

    enum Outcome: Equatable {
        case missing
        case sameContent
        case conflict
    }

    /// Same name is never enough: an existing file counts as already archived only when its bytes match.
    func outcome(for file: InboxAgentPreview.FileEntry) -> Outcome {
        guard let archiveRoot else { return .missing }
        let destination = archiveRoot.appending(path: file.archivedAs, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: destination.path) else { return .missing }
        guard let sha = file.sha256, probe.state(destination) == .local,
              let data = try? Data(contentsOf: destination, options: .mappedIfSafe) else { return .conflict }
        return AssetHashing.sha256Hex(data) == sha ? .sameContent : .conflict
    }

    /// Foundation resolves symlinks only on a path that exists, so a file not written yet (an `--out`
    /// target) is resolved through its folder; otherwise /var and /private/var would compare unequal.
    static func canonical(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if FileManager.default.fileExists(atPath: standardized.path) { return standardized.resolvingSymlinksInPath() }
        let parent = standardized.deletingLastPathComponent()
        guard parent.path != standardized.path else { return standardized }
        return canonical(parent).appending(path: standardized.lastPathComponent)
    }

    static func isInside(_ url: URL, of root: URL) -> Bool {
        let path = canonical(url).path
        let rootPath = canonical(root).path
        return path == rootPath || path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
    }
}
