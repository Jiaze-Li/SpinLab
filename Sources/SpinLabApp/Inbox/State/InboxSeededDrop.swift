import Foundation
import SpinLabCore

/// Test-only start-up drop (#655): an isolated test launch (`IsolatedLaunch`) may name a folder, inside its own
/// config directory, that the Inbox plans at start-up through the same entry a dropped folder uses. The system open
/// panel and drag-and-drop cannot be driven by background GUI acceptance, so this is the page's non-GUI entry.
/// An ordinary launch never reads the file.
enum InboxSeededDrop {
    static let fileName = "seed_inbox_drop.txt"

    /// The folder named by `seed_inbox_drop.txt` (one path relative to the config directory), or nothing for an
    /// ordinary launch, a missing file, or a path that leaves the config directory.
    static func folders(configDirectory: URL? = IsolatedLaunch.active?.configDirectory) -> [URL] {
        guard let configDirectory,
              let text = try? String(contentsOf: configDirectory.appending(path: fileName, directoryHint: .notDirectory), encoding: .utf8)
        else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let name = line.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.hasPrefix("/"), !name.split(separator: "/").contains("..") else { return nil }
            let folder = configDirectory.appending(path: name, directoryHint: .isDirectory)
            // A link inside the config directory must not lead out of it.
            let root = configDirectory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            return folder.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root) ? folder : nil
        }
    }
}
