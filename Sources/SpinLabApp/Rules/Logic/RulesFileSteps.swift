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

    /// A JSON file decoded, or nil when it cannot be read or decoded. That failure is logged:
    /// the caller goes on without it.
    static func decodeJSON<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            AppLogger.shared.error(.import, "Rules: \(url.lastPathComponent) unreadable",
                                   metadata: ["reason": error.localizedDescription])
            return nil
        }
    }
}
