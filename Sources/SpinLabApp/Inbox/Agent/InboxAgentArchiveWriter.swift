import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The only way the local Agent writes into the researcher's personal archive (#528).
///
/// It can add a file and nothing else: there is no operation to change, replace, move or delete a
/// file that is in the archive. A file is first copied next to its destination under a name of its own,
/// checked against the bytes the confirmed plan saw, and only then given its final name with a rename
/// that fails when that name is taken, so an existing archive file is never overwritten, not even in a
/// race. The original file is only read.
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
        let staging = folder.appending(path: Self.stagingPrefix + UUID().uuidString, directoryHint: .notDirectory)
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
        switch Self.renameWithoutReplacing(staging, to: destination) {
        case .renamed:
            break
        case .nameTaken:
            removeStaging(staging)
            return sameBytes(destination, expectedSHA256) ? .alreadyPresent : .conflict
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

    enum RenameResult: Equatable {
        case renamed
        case nameTaken
        case failed(String)
    }

    /// An atomic rename that refuses to replace an existing name (macOS `renamex_np` with `RENAME_EXCL`).
    static func renameWithoutReplacing(_ from: URL, to: URL) -> RenameResult {
        #if canImport(Darwin)
        let status = from.withUnsafeFileSystemRepresentation { fromPath in
            to.withUnsafeFileSystemRepresentation { toPath -> Int32 in
                guard let fromPath, let toPath else { return -1 }
                return renamex_np(fromPath, toPath, UInt32(RENAME_EXCL))
            }
        }
        if status == 0 { return .renamed }
        if errno == EEXIST { return .nameTaken }
        return .failed(String(cString: strerror(errno)))
        #else
        return .failed("adding to the archive needs macOS")
        #endif
    }
}
