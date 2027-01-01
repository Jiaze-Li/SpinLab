import CryptoKit
import Foundation
import SpinLabCore

// MARK: - Restore: only into an empty folder, never over an existing Library

extension LibraryV2BackupService {
    /// Copies a verified snapshot into `targetURL` (missing or empty), checks the copy against the
    /// manifest with the same conditions as a backup, and only then marks it as restored. A failure
    /// removes what was copied. The original Library, the settings and the backup are never touched;
    /// choosing the restored folder as the Library root is the user's normal "select root" step.
    func restore(backupURL: URL, to targetURL: URL) throws {
        try withVerifiedVersion(backupURL) { folder, manifest in
            try copyVerifiedBackup(folder, manifest: manifest, to: targetURL)
        }
    }

    func withVerifiedVersion<T>(_ url: URL, _ body: (URL, V2BackupManifest) throws -> T) throws -> T {
        guard url.lastPathComponent.hasPrefix(FrozenSnapshot.prefix) else { return try body(url, verifyBackup(at: url)) }
        return try withScratch { work in
            let snapshot = try FrozenSnapshot(file: URL(fileURLWithPath: url.path, isDirectory: false))
            let rebuilt = try snapshot.rebuild(in: work)
            guard try Self.libraryID(rootURL: rebuilt) == snapshot.manifest.libraryId else {
                throw FrozenSnapshot.invalid("Wrong Library identity")
            }
            return try body(rebuilt, verifyBackup(at: rebuilt))
        }
    }

    func exportFile(_ path: String, from url: URL, to target: URL) throws {
        try withVerifiedVersion(url) { root, manifest in
            guard let entry = manifest.files.first(where: { $0.path == path }) else {
                throw FrozenSnapshot.invalid("File absent from this snapshot")
            }
            let data = try Data(contentsOf: root.appending(path: entry.path))
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == entry.sha256 else {
                throw FrozenSnapshot.invalid("File changed during export")
            }
            try data.write(to: target, options: .withoutOverwriting)
        }
    }

    private func copyVerifiedBackup(_ backupURL: URL, manifest: V2BackupManifest, to targetURL: URL) throws {
        var isDirectory: ObjCBool = false
        let targetExists = fileManager.fileExists(atPath: targetURL.path, isDirectory: &isDirectory)
        if targetExists {
            guard isDirectory.boolValue else { throw V2BackupError.restoreTargetNotEmpty(targetURL.path) }
            let entries = try fileManager.contentsOfDirectory(atPath: targetURL.path).filter { $0 != ".DS_Store" }
            guard entries.isEmpty else { throw V2BackupError.restoreTargetNotEmpty(targetURL.path) }
        }
        try LibraryWriteLease.shared.ensureWritable(targetURL)
        try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
        do {
            for directory in manifest.directories {
                try fileManager.createDirectory(at: targetURL.appending(path: directory), withIntermediateDirectories: true)
            }
            for entry in manifest.files {
                try fileManager.copyItem(at: backupURL.appending(path: entry.path), to: targetURL.appending(path: entry.path))
            }
            try verifyTree(root: targetURL, manifest: manifest, allowedExtra: [])
            try V2BackupTree.flushAll(root: targetURL, fileManager: fileManager)
            try writeRestoredMarker(manifest: manifest, backupURL: backupURL, targetURL: targetURL)
        } catch {
            discardPartialRestore(targetURL: targetURL, removeTarget: !targetExists)
            throw error
        }
    }

    private func writeRestoredMarker(manifest: V2BackupManifest, backupURL: URL, targetURL: URL) throws {
        let record: [String: Any] = [
            "backupName": backupURL.lastPathComponent,
            "backupCreatedAtUTC": manifest.createdAtUTC,
            "restoredAtUTC": ISO8601DateFormatter().string(from: now()),
            "libraryId": manifest.libraryId ?? NSNull()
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
