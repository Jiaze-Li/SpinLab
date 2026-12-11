import Foundation

// MARK: - WP0 — restore: only into an empty folder, never over an existing Library

extension LibraryV2BackupService {
    /// Copies a verified snapshot into `targetURL` (missing or empty), checks the copy against the
    /// manifest with the same conditions as a backup, and only then marks it as restored. A failure
    /// removes what was copied. The original Library, the settings and the backup are never touched;
    /// choosing the restored folder as the Library root is the user's normal "select root" step.
    @discardableResult
    func restore(backupURL: URL, to targetURL: URL) throws -> V2BackupManifest {
        let manifest = try verifyBackup(at: backupURL)

        var isDirectory: ObjCBool = false
        let targetExists = fileManager.fileExists(atPath: targetURL.path, isDirectory: &isDirectory)
        if targetExists {
            guard isDirectory.boolValue else { throw V2BackupError.restoreTargetNotEmpty(targetURL.path) }
            let entries = try fileManager.contentsOfDirectory(atPath: targetURL.path).filter { $0 != ".DS_Store" }
            guard entries.isEmpty else { throw V2BackupError.restoreTargetNotEmpty(targetURL.path) }
        }
        try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
        do {
            for directory in manifest.directories {
                try fileManager.createDirectory(at: targetURL.appending(path: directory), withIntermediateDirectories: true)
            }
            for entry in manifest.files {
                let destination = targetURL.appending(path: entry.path)
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.copyItem(at: backupURL.appending(path: entry.path), to: destination)
            }
            try V2BackupTree.flushAll(root: targetURL, fileManager: fileManager)
            try verifyTree(root: targetURL, manifest: manifest, allowedExtra: [])
            try writeRestoredMarker(manifest: manifest, backupURL: backupURL, targetURL: targetURL)
        } catch {
            discardPartialRestore(targetURL: targetURL, removeTarget: !targetExists)
            throw error
        }
        return manifest
    }

    private func writeRestoredMarker(manifest: V2BackupManifest, backupURL: URL, targetURL: URL) throws {
        let record: [String: Any] = [
            "backupName": backupURL.lastPathComponent,
            "backupCreatedAtUTC": manifest.createdAtUTC,
            "restoredAtUTC": ISO8601DateFormatter().string(from: now()),
            "libraryId": manifest.libraryId ?? NSNull()
        ]
        let data = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: targetURL.appending(path: Self.restoredMarkerPath), options: .atomic)
    }

    /// Removes what a failed restore copied. A leftover that cannot be removed is reported by the
    /// caller's original error and is visible as a non-empty folder, which the next restore refuses.
    private func discardPartialRestore(targetURL: URL, removeTarget: Bool) {
        do {
            for folder in V2BackupTree.rootFolders {
                let url = targetURL.appending(path: folder)
                if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
            }
            if removeTarget { try fileManager.removeItem(at: targetURL) }
        } catch {
            return // failure-handled: the original restore error is rethrown; a leftover keeps the folder non-empty so it is never reused
        }
    }
}
