import Foundation
import Observation
import SpinLabCore

enum RulesBookState: Equatable {
    case notConfigured
    case incompleteBook([String])
    case ready
}

@MainActor
@Observable
final class RulesBookSettings {
    private(set) var rulesBookURL: URL?
    /// Why the saved Rules Book choice was not used, when its settings file is damaged or names a folder that is gone.
    private(set) var loadProblem: String?
    let internalPaths: AppInternalPaths

    var rulesBookPaths: RulesConfigPaths? {
        guard let url = rulesBookURL else { return nil }
        return RulesConfigPaths(configDirectoryURL: url)
    }

    init(internalPaths: AppInternalPaths = AppInternalPaths()) {
        self.internalPaths = internalPaths
        loadFromDisk()
    }

    func configure(url: URL) {
        if let isolation = IsolatedLaunch.active, !isolation.authorizes(url) {
            AppLogger.shared.warning(.system, "Isolated test mode: Rules Book must stay inside the isolated folders",
                                     metadata: ["path": url.path])
            return
        }
        rulesBookURL = url
        loadProblem = nil
        saveToDisk()
    }

    /// Runs Rule Book migration/bootstrap and configures the shared `RuleLoader` with the
    /// currently selected Rule Book, then reloads its cache.
    ///
    /// This must run before any production object that derives state from rules (registry
    /// indexing, substrate rule lookups, import pipelines, etc.) is constructed — callers own
    /// that ordering by invoking this first. Idempotent and cheap to call more than once.
    func prepareAndConfigureRuleLoader() {
        WorkflowRegistryRetirementService(paths: rulesBookPaths).runIfNeeded()
        if let bookPaths = rulesBookPaths {
            RulesBookSeeding.seedMissingRuleFilesIfNeeded(paths: bookPaths)
            RulesBootstrapper.migrateRulesBookIfNeeded(paths: bookPaths, internalPaths: internalPaths)
            RulesBootstrapper.seedLibraryImportRulesIfNeeded(paths: bookPaths)
        }
        RuleLoader.configure(bookPaths: rulesBookPaths, internalPaths: internalPaths)
        _ = RuleLoader.shared.reloadCached()
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        let settingsURL = internalPaths.rulesBookSettingsURL
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return }
        let raw: Stored
        do {
            raw = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: settingsURL))
        } catch {
            loadProblem = "The saved Rules Book choice could not be read (\(settingsURL.lastPathComponent)): \(error.localizedDescription)"
            AppLogger.shared.error(.system, "RulesBookSettings: settings file could not be read",
                                   metadata: ["path": settingsURL.path, "reason": error.localizedDescription])
            return
        }
        guard !raw.rulesBookPath.isEmpty else { return }
        let resolved = URL(fileURLWithPath: raw.rulesBookPath)
            .standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir),
              isDir.boolValue else {
            AppLogger.shared.warning(.system, "RulesBookSettings: configured path no longer exists",
                                     metadata: ["path": raw.rulesBookPath])
            loadProblem = "The saved Rules Book folder no longer exists: \(raw.rulesBookPath)"
            return
        }
        rulesBookURL = resolved
    }

    private func saveToDisk() {
        guard let url = rulesBookURL else { return }
        guard let data = try? JSONEncoder().encode(Stored(rulesBookPath: url.path)) else { return }
        do {
            try FileManager.default.createDirectory(
                at: internalPaths.appSupportDirectoryURL,
                withIntermediateDirectories: true)
            try data.write(to: internalPaths.rulesBookSettingsURL, options: .atomic)
        } catch {
            AppLogger.shared.error(.system, "RulesBookSettings: save failed",
                                   metadata: ["reason": error.localizedDescription])
        }
    }

    private struct Stored: Codable {
        var rulesBookPath: String
    }
}
