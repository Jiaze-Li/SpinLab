import Foundation
import SpinLabCore

final class LibrarySettingsStore {
    private let fileManager = FileManager.default
    private let logger = AppLogger.shared
    let settingsURL: URL
    /// Set only for an isolated test launch: the Library Root is forced to the
    /// isolated one and nothing from the settings file can redirect elsewhere.
    private let isolation: IsolatedLaunch.Configuration?
    private var ephemeralDirectoryURL: URL?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    convenience init() {
        if let isolation = IsolatedLaunch.active {
            self.init(
                settingsURL: isolation.configDirectory.appending(path: AppInternalPaths.settingsName),
                isolation: isolation
            )
            return
        }
        if AppInternalPaths.isRunningTests() {
            let tempDir = FileManager.default.temporaryDirectory
                .appending(path: "spinlab-test-settings-\(UUID().uuidString)", directoryHint: .isDirectory)
            self.init(
                settingsURL: tempDir.appending(path: AppInternalPaths.settingsName),
                isolation: nil
            )
            self.ephemeralDirectoryURL = tempDir
            return
        }
        let appSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
        let spinLabURL = AppInternalPaths.userDataDirectory(in: appSupportURL)
        let url = spinLabURL.appending(path: AppInternalPaths.settingsName)
        self.init(settingsURL: url, isolation: nil)
    }

    init(settingsURL: URL, isolation: IsolatedLaunch.Configuration? = nil) {
        if AppInternalPaths.isRunningTests() {
            precondition(
                !IsolatedLaunch.isInsideProductionProtectedPath(settingsURL),
                "Test process must not use production LibrarySettingsStore path: \(settingsURL.path)"
            )
        }
        self.settingsURL = settingsURL
        self.isolation = isolation

        encoder = LibraryJSON.encoder()

        decoder = LibraryJSON.decoder()

        do {
            try fileManager.createDirectory(
                at: settingsURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            logger.warning(.library, "Failed to create Library settings directory", metadata: [
                "path": settingsURL.deletingLastPathComponent().path,
                "error": error.localizedDescription
            ])
        }
    }

    deinit {
        guard let ephemeralDirectoryURL else { return }
        do {
            try fileManager.removeItem(at: ephemeralDirectoryURL)
        } catch {
            logger.warning(.library, "Failed to remove a test settings folder", metadata: [
                "path": ephemeralDirectoryURL.path,
                "error": error.localizedDescription
            ])
        }
    }

    func load() -> LibrarySettings {
        let loaded = loadStored()
        return isolation?.enforced(on: loaded) ?? loaded
    }

    private func loadStored() -> LibrarySettings {
        guard fileManager.fileExists(atPath: settingsURL.path) else {
            return .default
        }
        let data: Data
        do {
            data = try Data(contentsOf: settingsURL)
        } catch {
            logger.error(.library, "Failed to read library settings", metadata: [
                "path": settingsURL.path,
                "reason": error.localizedDescription
            ])
            return .default
        }
        do {
            let settings = try decoder.decode(LibrarySettings.self, from: data)
            if let rootPath = settings.rootPath, !rootPath.isEmpty,
               !fileManager.fileExists(atPath: rootPath) {
                logger.warning(.library, "Library rootPath does not exist on disk", metadata: [
                    "rootPath": rootPath
                ])
            }
            return settings
        } catch {
            logger.error(.library, "Failed to decode library settings (corrupt file, using defaults)", metadata: [
                "path": settingsURL.path,
                "reason": error.localizedDescription
            ])
            return .default
        }
    }

    func save(_ settings: LibrarySettings) throws {
        let data: Data
        do {
            data = try encoder.encode(settings)
        } catch {
            logger.error(.library, "Failed to encode library settings", metadata: [
                "reason": error.localizedDescription
            ])
            throw AppError.io("Could not encode Library settings: \(error.localizedDescription)")
        }

        if fileManager.fileExists(atPath: settingsURL.path) {
            let backupURL = settingsURL.appendingPathExtension(AppInternalPaths.backupExtension)
            do {
                if fileManager.fileExists(atPath: backupURL.path) {
                    try fileManager.removeItem(at: backupURL)
                }
                try fileManager.copyItem(at: settingsURL, to: backupURL)
            } catch {
                logger.warning(.library, "Failed to write settings backup before save (safety net unavailable for this write)", metadata: [
                    "backupPath": backupURL.path,
                    "reason": error.localizedDescription
                ])
            }
        }

        do {
            try AtomicFileWriter.writeInExistingDirectory(data, to: settingsURL)
        } catch {
            logger.error(.library, "Failed to persist library settings", metadata: [
                "path": settingsURL.path,
                "reason": error.localizedDescription
            ])
            throw AppError.io("Could not save Library settings: \(error.localizedDescription)")
        }
    }

    /// Saves where the caller has no way to tell the user: a failure is only logged (inside `save`), as before #618.
    /// Every call is a swallowed failure still to be reported; #375 owns clearing them. Only the archive-folder edits
    /// (Settings and CLI) call `save` and report the error.
    func saveLoggingFailure(_ settings: LibrarySettings) {
        try? save(settings)
    }
}
