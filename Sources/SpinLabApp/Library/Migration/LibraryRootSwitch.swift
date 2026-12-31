import Foundation
import SpinLabCore

/// WP8 — the settings side of switching to the migrated Library and back (design-11 §6.2 step 7).
///
/// Switching changes the root and its bookmark and nothing else; the bookmark must really exist and
/// resolve to the new folder, or the sandbox would later treat the new root as unavailable. Going
/// back restores the whole previous settings, not a re-derivation of them.
enum LibraryRootSwitch {
    static func makeBookmark(for url: URL) throws -> Data {
        do {
            let data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            var stale = false
            let resolved = try URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
            guard resolved.standardizedFileURL.path == url.standardizedFileURL.path else {
                throw MigrationError.bookmarkFailed("it resolves to a different folder")
            }
            return data
        } catch let error as MigrationError {
            throw error
        } catch {
            throw MigrationError.bookmarkFailed(error.localizedDescription)
        }
    }

    static func switchRoot(
        settings: LibrarySettings, to newRoot: URL, makeBookmark: (URL) throws -> Data = LibraryRootSwitch.makeBookmark
    ) throws -> LibrarySettings {
        if let backup = settings.backupPath {
            let root = newRoot.standardizedFileURL.path
            let backupPath = URL(fileURLWithPath: backup).standardizedFileURL.path
            if backupPath == root || backupPath.hasPrefix(root + "/") || root.hasPrefix(backupPath + "/") {
                throw MigrationError.settingsOverlap("the backup folder overlaps the new Library")
            }
        }
        var switched = settings
        switched.rootBookmarkData = try makeBookmark(newRoot)
        switched.rootPath = newRoot.path
        return switched
    }

    /// The settings as they were before the switch, whatever happened to them since.
    static func rollback(to previous: LibrarySettings) -> LibrarySettings { previous }

    // MARK: Command-line use (the settings file of this Mac)

    private static func previousSettingsURL(_ reportDirectory: URL) -> URL { reportDirectory.appending(path: "settings_before_switch.json") }

    /// Remembers the whole current settings in the report folder, then points the Library root at `newRoot`.
    /// A rerun after the switch already happened keeps the first record, so rollback still finds the settings
    /// from before the switch rather than the switched ones.
    static func apply(
        newRoot: URL, reportDirectory: URL, store: LibrarySettingsStore = LibrarySettingsStore(),
        faultHook: ((MigrationFaultPoint) throws -> Void)? = nil
    ) throws {
        let current = store.load()
        let switched = try switchRoot(settings: current, to: newRoot)
        try LibraryWriteLease.shared.ensureWritable(reportDirectory)
        try FileManager.default.createDirectory(at: reportDirectory, withIntermediateDirectories: true)
        let record = previousSettingsURL(reportDirectory)
        let alreadySwitched = current.rootPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == newRoot.standardizedFileURL.path
        if !(alreadySwitched && FileManager.default.fileExists(atPath: record.path)) {
            let encoder = LibraryJSON.encoder(.compactISO)
            try AtomicFileWriter.writeInExistingDirectory(encoder.encode(current), to: record)
        }
        try faultHook?(.beforeSettingsSwitch)
        store.saveLoggingFailure(switched)
        try faultHook?(.afterSettingsSwitch)
    }

    /// Puts the settings back exactly as `apply` found them. False when there is nothing to restore.
    @discardableResult
    static func restore(reportDirectory: URL, store: LibrarySettingsStore = LibrarySettingsStore()) throws -> Bool {
        let url = previousSettingsURL(reportDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let decoder = LibraryJSON.decoder()
        store.saveLoggingFailure(rollback(to: try decoder.decode(LibrarySettings.self, from: Data(contentsOf: url))))
        return true
    }
}
