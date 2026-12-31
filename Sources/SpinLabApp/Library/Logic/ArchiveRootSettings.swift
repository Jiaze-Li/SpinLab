import Foundation
import SpinLabCore

/// The Library settings' list "batch prefix -> personal archive folder" (#599): which edits are allowed and how the
/// list reads. The settings screen and the Inbox Agent share validation and persistence.
enum ArchiveRootSettings {
    enum Refusal: Error, Equatable {
        case emptyPrefix
        case notAFolder
        case libraryOverlap
        case outsideIsolation
        case persistence(String)

        var text: String {
            switch self {
            case let .persistence(reason): return reason
            case .emptyPrefix: return "Enter a batch prefix, for example PN."
            case .notAFolder: return "Choose an existing folder."
            case .libraryOverlap: return "The archive folder and the Library may not contain each other."
            case .outsideIsolation: return "Isolated test mode: the archive folder must stay inside the isolated test folders."
            }
        }
    }

    static func key(_ prefix: String) -> String { prefix.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }

    /// The list sorted by prefix.
    static func entries(_ settings: LibrarySettings) -> [(prefix: String, path: String)] {
        (settings.archiveRootsByPrefix ?? [:]).map { (prefix: $0.key, path: $0.value) }.sorted { $0.prefix < $1.prefix }
    }

    /// The folders of the list as URLs, for the Inbox Agent.
    static func urls(_ settings: LibrarySettings) -> [String: URL] {
        (settings.archiveRootsByPrefix ?? [:]).mapValues { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Each archive folder once, for reading: several prefixes may share one.
    static func folders(_ settings: LibrarySettings) -> [URL] {
        Set((settings.archiveRootsByPrefix ?? [:]).values).sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func setting(
        _ folder: URL, for prefix: String, in settings: LibrarySettings, isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active
    ) -> Result<LibrarySettings, Refusal> {
        let name = key(prefix)
        guard !name.isEmpty else { return .failure(.emptyPrefix) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(.notAFolder)
        }
        if let root = settings.rootPath.flatMap({ $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }) {
            let (a, b) = (IsolatedLaunch.canonical(folder), IsolatedLaunch.canonical(root))
            if a.path == b.path || IsolatedLaunch.isInside(a, of: b) || IsolatedLaunch.isInside(b, of: a) {
                return .failure(.libraryOverlap)
            }
        }
        if let isolation, !isolation.authorizes(folder) { return .failure(.outsideIsolation) }
        var result = settings
        var list = result.archiveRootsByPrefix ?? [:]
        list[name] = folder.path
        result.archiveRootsByPrefix = list
        return .success(result)
    }

    static func removing(_ prefix: String, from settings: LibrarySettings) -> LibrarySettings {
        var result = settings
        var list = result.archiveRootsByPrefix ?? [:]
        list[key(prefix)] = nil
        result.archiveRootsByPrefix = list.isEmpty ? nil : list
        return result
    }

    /// The one save entry for an edit of the list, used by the settings screen and by `--inbox-agent archive-folders`:
    /// validates (`setting`), then saves through the Library settings store.
    static func save(
        _ folder: URL, for prefix: String, in settings: LibrarySettings, store: LibrarySettingsStore,
        isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active
    ) -> Result<LibrarySettings, Refusal> {
        setting(folder, for: prefix, in: settings, isolation: isolation).flatMap { persist($0, store: store) }
    }

    static func saveRemoving(
        _ prefix: String, from settings: LibrarySettings, store: LibrarySettingsStore
    ) -> Result<LibrarySettings, Refusal> {
        persist(removing(prefix, from: settings), store: store)
    }

    private static func persist(_ updated: LibrarySettings, store: LibrarySettingsStore) -> Result<LibrarySettings, Refusal> {
        do {
            try store.save(updated)
            return .success(updated)
        } catch {
            return .failure(.persistence(error.localizedDescription))
        }
    }
}
