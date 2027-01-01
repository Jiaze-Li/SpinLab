import Foundation
import CryptoKit

extension SpinLabAppState {

    func existingImportedOriginalPaths() -> Set<String> {
        var paths: Set<String> = []

        for pending in inboxFeatureStore.pendingImports {
            if let original = pending.originalFilePath {
                paths.insert(normalizedPath(original))
            }
        }

        for record in workbenchFeatureStore.archivedRecords {
            if let original = record.measurement.originalFilePath {
                paths.insert(normalizedPath(original))
            }
        }

        return paths
    }

    func existingImportedContentFingerprints() -> Set<String> {
        var fingerprints: Set<String> = []
        var seenPaths: Set<String> = []

        func collectFingerprint(from path: String?) {
            guard let path, !path.isEmpty else {
                return
            }
            let normalized = normalizedPath(path)
            guard seenPaths.insert(normalized).inserted else {
                return
            }
            guard let fingerprint = contentFingerprint(atPath: normalized) else {
                return
            }
            fingerprints.insert(fingerprint)
        }

        for pending in inboxFeatureStore.pendingImports {
            collectFingerprint(from: pending.sourceFilePath)
            collectFingerprint(from: pending.originalFilePath)
        }

        for record in workbenchFeatureStore.archivedRecords {
            collectFingerprint(from: record.dataset.sourceFilePath)
            collectFingerprint(from: record.dataset.originalFilePath)
            collectFingerprint(from: record.measurement.sourceFilePath)
            collectFingerprint(from: record.measurement.originalFilePath)
        }

        return fingerprints
    }

    func existingImportedFileNames() -> Set<String> {
        var names: Set<String> = []

        for pending in inboxFeatureStore.pendingImports {
            names.insert(pending.fileName.lowercased())
        }

        for record in workbenchFeatureStore.archivedRecords {
            let path = record.measurement.sourceFilePath
            let fileName = URL(fileURLWithPath: path).lastPathComponent.lowercased()
            if !fileName.isEmpty {
                names.insert(fileName)
            }
        }

        return names
    }

    private func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private func contentFingerprint(atPath path: String) -> String? {
        if let cached = contentFingerprintCache[path] {
            return cached
        }
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            return nil
        }
        let digest = SHA256.hash(data: data)
        let fingerprint = digest.map { String(format: "%02x", $0) }.joined()
        contentFingerprintCache[path] = fingerprint
        return fingerprint
    }
}
