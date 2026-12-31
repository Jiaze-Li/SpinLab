import Foundation
import SpinLabCore

/// The only way the local Agent writes into the researcher's personal archive (#528).
///
/// It can add a file and nothing else: there is no operation to change, replace, move or delete a
/// file that is in the archive. A file is first copied into the temporary folder under a name of its own,
/// checked against the bytes the confirmed plan saw, and only then moved to its final name with a rename
/// that fails when that name is taken, so an existing archive file is never overwritten, not even in a
/// race. The original file is only read. Nothing in the archive is renamed or deleted, so this also works in
/// an archive whose access rules only let files be added.
///
/// A rename cannot reach another volume. For an archive there, the copy is made next to its destination
/// instead, which needs an archive that lets SpinLab rename and delete that copy.
///
/// Limit, stated plainly: this protects what SpinLab itself does. The operating system does not stop
/// another program, or the Agent's own shell, from writing in the archive folder.
struct InboxAgentArchiveWriter {
    static let stagingPrefix = ".spinlab-adding-"

    enum Outcome: Equatable {
        /// Copied, checked and given its name.
        case added
        /// The archive already holds this name with the same bytes; nothing was written.
        case alreadyPresent
        /// The archive holds this name with other or unreadable bytes; both files stay as they are.
        case conflict
        /// Nothing was added; `reason` says why.
        case failed(String)
    }

    let archiveRoot: URL
    var fileManager = FileManager.default
    var rename: (URL, URL) -> AtomicFileWriter.RenameResult = { AtomicFileWriter.renameWithoutReplacing($0, to: $1) }

    init(archiveRoot: URL) {
        self.archiveRoot = InboxAgentArchivePlanner.canonical(archiveRoot)
    }

    /// Adds `source` at `relativePath` under the archive root when its bytes still hash to `expectedSHA256`.
    func add(source: URL, expectedSHA256: String, at relativePath: String) -> Outcome {
        guard let destination = destination(for: relativePath) else {
            return .failed("The destination is not inside the personal archive.")
        }
        if fileManager.fileExists(atPath: destination.path) || isSymlink(destination) {
            return sameBytes(destination, expectedSHA256) ? .alreadyPresent : .conflict
        }
        let folder = destination.deletingLastPathComponent()
        // A folder on the way may be a link that leads out of the archive: check where it really is,
        // before any folder is made, and again once it exists.
        guard InboxAgentArchivePlanner.isInside(folder, of: archiveRoot) else {
            return .failed("The destination folder leads outside the personal archive.")
        }
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return .failed("The archive folder could not be created: \(error.localizedDescription)")
        }
        guard InboxAgentArchivePlanner.isInside(folder, of: archiveRoot) else {
            return .failed("The destination folder leads outside the personal archive.")
        }
        return copyAndRename(source, expectedSHA256, to: destination, stagingIn: fileManager.temporaryDirectory)
            ?? copyAndRename(source, expectedSHA256, to: destination, stagingIn: folder)
            ?? .failed("The copy could not be given its name: it is on another volume.")
    }

    /// Copies, checks and renames through a staging copy in `stagingFolder`; nil when that folder is on another
    /// volume than the destination, with nothing added.
    private func copyAndRename(_ source: URL, _ expectedSHA256: String, to destination: URL, stagingIn stagingFolder: URL) -> Outcome? {
        let staging = stagingFolder.appending(path: Self.stagingPrefix + UUID().uuidString, directoryHint: .notDirectory)
        do {
            try fileManager.copyItem(at: source, to: staging)
        } catch {
            removeStaging(staging)
            return .failed("The file could not be copied: \(error.localizedDescription)")
        }
        guard sameBytes(staging, expectedSHA256) else {
            removeStaging(staging)
            return .failed("The original file changed after the plan was confirmed, so nothing was added.")
        }
        switch rename(staging, destination) {
        case .renamed:
            break
        case .nameTaken:
            removeStaging(staging)
            return sameBytes(destination, expectedSHA256) ? .alreadyPresent : .conflict
        case .otherVolume:
            removeStaging(staging)
            return nil
        case let .failed(reason):
            removeStaging(staging)
            return .failed("The copy could not be given its name: \(reason)")
        }
        return sameBytes(destination, expectedSHA256) ? .added : .failed("The added file does not read back with the expected bytes.")
    }

    /// The destination under the archive root, or nil when the relative path would leave it.
    func destination(for relativePath: String) -> URL? {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, !relativePath.hasPrefix("/"), !parts.contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        let url = parts.reduce(archiveRoot) { $0.appending(path: $1) }
        return url.lastPathComponent.hasPrefix(Self.stagingPrefix) ? nil : url
    }

    /// True when the archive holds `relativePath` as a regular file with exactly these bytes.
    func holdsSameBytes(at relativePath: String, sha256: String) -> Bool {
        guard let url = destination(for: relativePath), InboxAgentArchivePlanner.isInside(url.deletingLastPathComponent(), of: archiveRoot) else { return false }
        return sameBytes(url, sha256)
    }

    private func sameBytes(_ url: URL, _ sha: String) -> Bool {
        guard !isSymlink(url), let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return AssetHashing.sha256Hex(data) == sha
    }

    private func isSymlink(_ url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    /// Only the writer's own staging copy, made in this call and never given an archive name, is removed.
    private func removeStaging(_ url: URL) {
        guard url.lastPathComponent.hasPrefix(Self.stagingPrefix) else { return }
        try? fileManager.removeItem(at: url)
    }
}
