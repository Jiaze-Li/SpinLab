import Foundation
import SpinLabCore

enum LibrarySampleEmptyCheckResult: Equatable, Sendable {
    case empty
    case nonEmpty(reasons: [String])
    case unreadable(reason: String)
}

/// Fail-closed read-only check determining whether a sample is truly empty
/// (no manual parameters, no measurements, no charts, no drawer files, and no unreadable artifacts).
struct LibrarySampleEmptyCheck {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func evaluate(sample: LibrarySample, rootURL: URL, libraryStore: LibraryStore) -> LibrarySampleEmptyCheckResult {
        var reasons: [String] = []

        // 1. Sample metadata / manual parameters
        let hasMetadata = sample.metadata.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let hasOrderedMetadata = sample.orderedMetadata.contains { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if hasMetadata || hasOrderedMetadata {
            reasons.append("Has manual metadata parameters")
        }
        if !sample.numericTags.isEmpty || !sample.numericDisplay.isEmpty {
            reasons.append("Has numeric parameters")
        }

        let layoutResolution = libraryStore.resolveLayout(at: rootURL)
        guard layoutResolution == .v2 else {
            return .unreadable(reason: "Library layout is invalid")
        }
        let sampleDir = libraryStore.drawerRootURL(for: sample, rootURL: rootURL)
        guard let diskSample = try? libraryStore.sampleRecords.read(in: sampleDir) else {
            return .unreadable(reason: "sample.json is missing or unreadable")
        }

        // Confirmed Result values on disk make the Sample non-empty (Definitions alone do not).
        if diskSample.results?.isEmpty == false {
            reasons.append("Has Sample Result values")
        }
        if diskSample.deviceGeometry?.isEmpty == false {
            reasons.append("Has device dimensions")
        }

        switch checkDrawerFiles(at: sampleDir) {
        case .ok(let hasFiles):
            if hasFiles {
                reasons.append("Has measurement or drawer files")
            }
        case .unreadable(let reason):
            return .unreadable(reason: reason)
        }

        // 3b. V2 registered assets (Source / Dataset links in the asset database).
        do {
            let uid = sample.sampleUID ?? sample.id
            if try LibraryAssetService.linkedAssetCount(sampleUID: uid, rootURL: rootURL) > 0 {
                reasons.append("Has registered data assets")
            }
        } catch {
            return .unreadable(reason: "Asset database is unreadable: \(error.localizedDescription)")
        }
        if reasons.isEmpty {
            return .empty
        }
        return .nonEmpty(reasons: deduplicated(reasons))
    }

    private enum DirectoryCheckResult {
        case ok(hasNonEmptyFiles: Bool)
        case unreadable(reason: String)
    }

    private func checkDrawerFiles(at sampleDir: URL) -> DirectoryCheckResult {
        guard fileManager.fileExists(atPath: sampleDir.path) else {
            return .unreadable(reason: "Sample directory is missing")
        }
        var didFail = false
        guard let enumerator = fileManager.enumerator(
            at: sampleDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [],
            errorHandler: { _, _ in
                didFail = true
                return false
            }
        ) else {
            return .unreadable(reason: "Sample directory cannot be enumerated")
        }

        while let item = enumerator.nextObject() as? URL {
            let name = item.lastPathComponent
            if name.hasPrefix(".") {
                continue
            }
            let values: URLResourceValues
            do {
                values = try item.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            } catch {
                return .unreadable(reason: "Sample drawer entry is unreadable: \(name)")
            }
            if values.isDirectory == true {
                continue
            }
            if values.isRegularFile == true, !SampleRecordStore.isRecord(fileName: name) {
                return .ok(hasNonEmptyFiles: true)
            }
        }
        if didFail {
            return .unreadable(reason: "Sample directory enumeration failed")
        }
        return .ok(hasNonEmptyFiles: false)
    }

    private func deduplicated(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
