import Foundation
import SpinLabCore

// MARK: - Restore: only into an empty folder, never over an existing Library

extension LibraryV2BackupService {
    /// Copies a verified snapshot into `targetURL` (missing or empty), checks the copy against the
    /// manifest with the same conditions as a backup, brings back what the backup left out (originals from
    /// `archiveFolders`, Dataset values made again), and only then marks it as restored. A failure removes what
    /// was copied. The original Library, the settings, the backup and the archive are never touched;
    /// choosing the restored folder as the Library root is the user's normal "select root" step.
    ///
    /// Returns the files that could not be brought back, such as an original that no archive folder has any more.
    /// Everything else is usable then, and SpinLab reports those files as missing where they are needed.
    @discardableResult
    func restore(backupURL: URL, to targetURL: URL, archiveFolders: [URL] = []) throws -> [V2BackupFileEntry] {
        let manifest = try verifyBackup(at: backupURL)

        var isDirectory: ObjCBool = false
        let targetExists = fileManager.fileExists(atPath: targetURL.path, isDirectory: &isDirectory)
        if targetExists {
            guard isDirectory.boolValue else { throw V2BackupError.restoreTargetNotEmpty(targetURL.path) }
            let entries = try fileManager.contentsOfDirectory(atPath: targetURL.path).filter { $0 != ".DS_Store" }
            guard entries.isEmpty else { throw V2BackupError.restoreTargetNotEmpty(targetURL.path) }
        }
        try LibraryWriteLease.shared.ensureWritable(targetURL)
        try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
        let missing: [V2BackupFileEntry]
        do {
            for directory in manifest.directories {
                try fileManager.createDirectory(at: targetURL.appending(path: directory), withIntermediateDirectories: true)
            }
            for entry in manifest.files {
                try fileManager.copyItem(at: backupURL.appending(path: entry.path), to: targetURL.appending(path: entry.path))
            }
            try verifyTree(root: targetURL, manifest: manifest, allowedExtra: [])
            missing = try V2BackupMeasurementData(archiveFolders: archiveFolders, fileManager: fileManager)
                .putBack(manifest.leftOut ?? [], in: targetURL)
            try V2BackupTree.flushAll(root: targetURL, fileManager: fileManager)
            try writeRestoredMarker(manifest: manifest, missing: missing, backupURL: backupURL, targetURL: targetURL)
        } catch {
            discardPartialRestore(targetURL: targetURL, removeTarget: !targetExists)
            throw error
        }
        return missing
    }

    private func writeRestoredMarker(manifest: V2BackupManifest, missing: [V2BackupFileEntry], backupURL: URL, targetURL: URL) throws {
        let record: [String: Any] = [
            "backupName": backupURL.lastPathComponent,
            "backupCreatedAtUTC": manifest.createdAtUTC,
            "restoredAtUTC": ISO8601DateFormatter().string(from: now()),
            "libraryId": manifest.libraryId ?? NSNull(),
            "missingFiles": missing.map(\.path)
        ]
        let data = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
        try AtomicFileWriter.writeInExistingDirectory(data, to: targetURL.appending(path: Self.restoredMarkerPath))
    }

    /// Removes what a failed restore copied. The restored marker goes first, and every removal is tried
    /// on its own, so one stubborn folder cannot leave a marker behind that makes the rest look like a
    /// finished restore. A leftover that cannot be removed keeps the folder non-empty, which the next
    /// restore refuses; the caller rethrows the original error.
    private func discardPartialRestore(targetURL: URL, removeTarget: Bool) {
        var doomed = [targetURL.appending(path: Self.restoredMarkerPath)]
        doomed += V2BackupTree.rootFolders.map { targetURL.appending(path: $0) }
        for url in doomed where fileManager.fileExists(atPath: url.path) {
            removeQuietly(url)
        }
        if removeTarget { removeQuietly(targetURL) }
    }

    private func removeQuietly(_ url: URL) {
        do {
            try fileManager.removeItem(at: url)
        } catch {
            return // failure-handled: the caller rethrows the original restore error; the leftover keeps the folder non-empty
        }
    }
}
