import Foundation
import SpinLabCore

/// Small Rules file steps (bootstrap and migration) whose failures are logged, not dropped (area rule R1).
enum RulesFileSteps {
    /// Removes the marker a failed migration left. No marker is the usual case and is not a failure.
    static func removeFailureMarker(_ url: URL, fileManager: FileManager) {
        do {
            try fileManager.removeItem(at: url)
        } catch let nsErr as NSError where nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileNoSuchFileError {
            return
        } catch {
            AppLogger.shared.warning(.import, "RulesBootstrapper: old migration failure marker could not be removed",
                                     metadata: ["reason": error.localizedDescription])
        }
    }

    /// The legacy measuring_condition.json for the backup, or nil when it cannot be read. The backup
    /// goes on without it, as before; the log says it was left out.
    static func readLegacyForBackup(_ url: URL) -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch {
            AppLogger.shared.warning(.import, "RulesBootstrapper migration backup: legacy measuring_condition.json unreadable; backed up without it",
                                     metadata: ["reason": error.localizedDescription])
            return nil
        }
    }

    /// A JSON file bundled with the app, decoded, or nil when it is missing from the bundle or unreadable.
    /// Unreadable is logged: the caller goes on without it.
    static func decodeBundled<T: Decodable>(_ type: T.Type, resource: String) -> T? {
        guard let url = Bundle.spinLabConfig.url(forResource: resource, withExtension: "json") else { return nil }
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            AppLogger.shared.error(.import, "RulesBootstrapper: bundled \(resource).json unreadable",
                                   metadata: ["reason": error.localizedDescription])
            return nil
        }
    }
}
