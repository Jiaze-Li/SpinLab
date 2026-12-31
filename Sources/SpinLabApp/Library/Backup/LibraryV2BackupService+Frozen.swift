import Foundation
import SpinLabCore

/// Seal a verified native snapshot in object order, then publish its original manifest last.
extension LibraryV2BackupService {
    func withScratch<T>(_ body: (URL) throws -> T) throws -> T {
        let temp = fileManager.temporaryDirectory.appending(path: "spinlab-stage-" + UUID().uuidString, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: temp) }
        return try body(temp)
    }

    func syncFrozen(root: URL, directory: URL, client: BackupFreeze) throws -> Outcome {
        let source = LibraryWriteLease.canonicalPath(of: root)
        let dest = LibraryWriteLease.canonicalPath(of: directory)
        guard source != dest, !source.hasPrefix(dest + "/"), !dest.hasPrefix(source + "/") else {
            throw V2BackupError.incomplete("Overlapping backup and Library")
        }
        try client.verify(directory)
        let versions = try fileManager.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(FrozenSnapshot.prefix) }.sorted()
        let last = try versions.last.map { try FrozenSnapshot(file: directory.appending(path: $0)) }
        return try withScratch { work in
            let staged = try createBackup(rootURL: root, backupDirectory: work)
            let manifest = try readManifest(at: staged)
            try FrozenSnapshot.validate(manifest)
            if let last {
                guard last.manifest.libraryId == manifest.libraryId else {
                    throw V2BackupError.incomplete("This folder belongs to a different Library")
                }
                try last.verifyObjects()
                if last.manifest.sameContents(as: manifest) {
                    try client.verify(directory)
                    return .unchangedFrozen(last.file)
                }
            }
            let stamp = String(staged.lastPathComponent.dropFirst(Self.snapshotPrefix.count))
            guard stamp > (last?.stamp ?? "") else { throw V2BackupError.incomplete("Check the backup clock") }
            var seen = Set<String>()
            var batch = [BackupFreeze.Item]()
            for entry in manifest.files where seen.insert(entry.sha256).inserted {
                let name = "obj-" + entry.sha256
                let destination = directory.appending(path: name)
                if fileManager.fileExists(atPath: destination.path) {
                    try FrozenSnapshot.localFile(destination)
                    guard try V2BackupTree.sha256Hex(of: destination) == entry.sha256 else {
                        throw FrozenSnapshot.invalid(entry.path)
                    }
                } else {
                    batch.append(.init(source: staged.appending(path: entry.path).path, name: name, sha256: entry.sha256))
                }
            }
            let original = try Data(contentsOf: staged.appending(path: V2BackupManifest.fileName))
            let packed = work.appending(path: "manifest.zlib")
            let compressed = try FrozenSnapshot.transform(original, operation: .compress)
            guard try FrozenSnapshot.transform(compressed, operation: .decompress) == original else {
                throw FrozenSnapshot.invalid("Manifest compression failed")
            }
            try compressed.write(to: packed)
            let digest = try V2BackupTree.sha256Hex(of: packed)
            let name = FrozenSnapshot.prefix + stamp + "-" + digest + FrozenSnapshot.suffix
            batch.append(.init(source: packed.path, name: name, sha256: digest))
            try client.publish(directory, batch)
            try client.verify(directory)
            let receipt = try FrozenSnapshot(file: directory.appending(path: name))
            guard receipt.bytes == original else { throw FrozenSnapshot.invalid("Wrong freeze receipt") }
            try receipt.verifyObjects()
            return .frozen(receipt.file)
        }
    }
}
