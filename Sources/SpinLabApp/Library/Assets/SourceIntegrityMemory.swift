import Foundation

/// Latest *known* integrity failure per Source (`rootPath|sourceID`), fed by the full hash check that
/// `LibraryAssetService.readSource` already performs. Library lists reuse it instead of hashing every file on
/// refresh. A later successful read clears it; it is not persisted, so after a restart a damaged copy is shown
/// as damaged only if it is missing or has the wrong size, until the next full check.
enum SourceIntegrityMemory {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var failures: [String: String] = [:]

    static func note(rootURL: URL, sourceID: String, failure: String?) {
        lock.lock(); defer { lock.unlock() }
        let key = rootURL.standardizedFileURL.path + "|" + sourceID
        if let failure { failures[key] = failure } else { failures.removeValue(forKey: key) }
    }

    static func knownFailure(rootURL: URL, sourceID: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return failures[rootURL.standardizedFileURL.path + "|" + sourceID]
    }
}
