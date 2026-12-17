import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Removes the input folders a cleaning run emptied (#576): a folder that held a deleted file, and each folder above
/// it up to and including the input root, once it holds nothing or only `.DS_Store` (also in folders below it). A hidden
/// folder is never removed and counts as content.
///
/// Only the input side is touched, never the personal archive. A folder that still holds any other file, a link or an
/// entry that cannot be read stays, and so does every folder above it. A folder is removed with `rmdir`, which refuses
/// a folder that is not empty, so a file that appears meanwhile is never deleted with it. As a data-safety guard, the
/// home folder, Desktop, Downloads, Documents, a cloud drive's root and a volume root are never removed, even empty.
struct InboxAgentEmptyInputFolders {
    let inputRoot: URL
    private let protectedPaths = Self.liveProtectedPaths()
    private let fileManager = FileManager.default
    private static let finderFile = ".DS_Store"

    init(inputRoot: URL) {
        self.inputRoot = InboxAgentArchivePlanner.canonical(inputRoot)
    }

    /// Removes what the deletion of `deleted` (input-relative file paths) emptied; returns the removed folders,
    /// relative to the input root ("." is the root itself), deepest first. `unreadable` paths and their parents stay.
    func removeEmptied(after deleted: [String], unreadable: [String]) -> [String] {
        var candidates = Set<String>()
        for path in deleted {
            var folder = InboxAgentOtherFilePlacement.parentFolder(of: path)
            while true {
                candidates.insert(folder)
                if folder == "." { break }
                folder = InboxAgentOtherFilePlacement.parentFolder(of: folder)
            }
        }
        func depth(_ path: String) -> Int { path == "." ? 0 : path.split(separator: "/").count }
        var removed: [String] = []
        for candidate in candidates.sorted(by: { (depth($0), $0) > (depth($1), $1) }) {
            guard !unreadable.contains(where: { InboxAgentOtherFilePlacement.isWithin($0, level: candidate) }),
                  candidate == "." || !candidate.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { continue }
            let url = candidate == "." ? inputRoot : inputRoot.appending(path: candidate, directoryHint: .isDirectory)
            guard isRealFolder(url), InboxAgentArchivePlanner.isInside(url, of: inputRoot), holdsNothing(url, depth: 0) else { continue }
            removed += removeTree(url, relative: candidate)
        }
        return removed
    }

    /// True when the folder holds only `.DS_Store` files and folders that hold nothing, and none of them is protected.
    private func holdsNothing(_ folder: URL, depth: Int) -> Bool {
        guard depth < 64, !isProtected(folder), let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return false }
        return names.allSatisfy { name in
            let child = folder.appending(path: name)
            if name == Self.finderFile { return isRegularFile(child) }
            // A hidden folder (`.Trashes`, `.Spotlight-V100`, a backup's folder) is content: it and its parents stay.
            return !name.hasPrefix(".") && isRealFolder(child) && holdsNothing(child, depth: depth + 1)
        }
    }

    private func removeTree(_ folder: URL, relative: String) -> [String] {
        var removed: [String] = []
        for name in (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let child = folder.appending(path: name)
            if name == Self.finderFile, isRegularFile(child) {
                _ = unlink(child.path)
            } else if isRealFolder(child) {
                removed += removeTree(child, relative: relative == "." ? name : relative + "/" + name)
            }
        }
        if rmdir(folder.path) == 0 { removed.append(relative) }
        return removed
    }

    private func isProtected(_ url: URL) -> Bool {
        protectedPaths.contains(InboxAgentArchivePlanner.canonical(url).path)
    }

    private func isRealFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Folders a cleaning run never removes: "/", the home folder and every folder above it, Desktop, Downloads,
    /// Documents, the roots of cloud drives and every volume's root.
    static func liveProtectedPaths() -> Set<String> {
        let fileManager = FileManager.default
        let home = InboxAgentArchivePlanner.canonical(fileManager.homeDirectoryForCurrentUser)
        var urls: [URL] = [URL(fileURLWithPath: "/", isDirectory: true)]
        var above = home
        while above.path != "/" {
            urls.append(above)
            above = above.deletingLastPathComponent()
        }
        urls += ["Desktop", "Downloads", "Documents", "Library/Mobile Documents/com~apple~CloudDocs"].map { home.appending(path: $0, directoryHint: .isDirectory) }
        for parent in [home.appending(path: "Library/CloudStorage", directoryHint: .isDirectory), URL(fileURLWithPath: "/Volumes", isDirectory: true)] {
            urls.append(parent)
            urls += ((try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? []).map { parent.appending(path: $0, directoryHint: .isDirectory) }
        }
        return Set(urls.map { InboxAgentArchivePlanner.canonical($0).path })
    }
}
