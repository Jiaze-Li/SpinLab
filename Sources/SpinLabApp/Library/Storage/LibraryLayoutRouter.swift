import Foundation
import SpinLabCore

/// On-disk layout versions and the checks that select a safe storage layout.
enum LibraryLayoutVersion: Int, Codable, Equatable, Sendable {
    case v1 = 1
    case v2 = 2
}

struct LibraryLayoutMarker: Codable, Equatable, Sendable {
    var version: Int
}

enum LibraryLayoutError: LocalizedError, Equatable, Sendable {
    case missingVersionMarkerForRecords
    case unknownVersion(Int)
    case corruptVersionMarker(String)
    case mixedLayouts(String)
    case layoutMismatch(String)
    case v2UnsupportedOperation(String)
    case duplicateSampleUID(String)
    case invalidV2SampleRecord(String)

    var errorDescription: String? {
        switch self {
        case .missingVersionMarkerForRecords:
            return "Library contains 'records/' without '_spinlab/layout_version.json'. Refusing write (fail-closed)."
        case let .unknownVersion(version):
            return "Unsupported Library layout version \(version) in '_spinlab/layout_version.json'. Refusing write (fail-closed)."
        case let .corruptVersionMarker(reason):
            return "Corrupt '_spinlab/layout_version.json': \(reason). Refusing write (fail-closed)."
        case let .mixedLayouts(reason):
            return "Mixed V1/V2 Library layout detected: \(reason). Refusing write (fail-closed)."
        case let .layoutMismatch(reason):
            return "Library layout mismatch: \(reason). Refusing write (fail-closed)."
        case let .v2UnsupportedOperation(operation):
            return "Operation '\(operation)' is not yet supported on Storage v2 libraries and was refused to prevent writing to V1 paths."
        case let .duplicateSampleUID(uid):
            return "Duplicate sampleUID '\(uid)' detected in Storage v2 library. Refusing write (fail-closed)."
        case let .invalidV2SampleRecord(reason):
            return "Invalid Storage v2 sample record: \(reason). Refusing write (fail-closed)."
        }
    }
}

enum LibraryLayoutResolution: Equatable, Sendable {
    case v1
    case v2
    case uninitialized
    case invalid(LibraryLayoutError)

    var isV2: Bool {
        if case .v2 = self { return true }
        return false
    }
}

enum LibraryLayoutRouter {
    static let markerRelativePath = "_spinlab/layout_version.json"

    static func markerURL(at rootURL: URL) -> URL {
        rootURL.appending(path: markerRelativePath)
    }

    /// True when `rootPath` is a Library root that resolves to the V2 layout.
    static func isV2(rootPath: String?) -> Bool {
        guard let rootPath, !rootPath.isEmpty else { return false }
        return resolve(rootURL: URL(fileURLWithPath: rootPath)).isV2
    }

    static func resolve(rootURL: URL, fileManager: FileManager = .default) -> LibraryLayoutResolution {
        var isRootDir: ObjCBool = false
        let rootExists = fileManager.fileExists(atPath: rootURL.path, isDirectory: &isRootDir)
        if rootExists && !isRootDir.boolValue {
            return .invalid(.layoutMismatch("Library root '\(rootURL.path)' is not a directory."))
        }
        guard rootExists else {
            return .uninitialized
        }

        // The chosen root may itself be a link. Check each child before descending,
        // including dangling links that fileExists would treat as missing.
        for path in ["_spinlab", markerRelativePath, "index", "index/library_index.json", "batches", "samples",
                     "records", "records/batches", "records/samples", stagingName] {
            var info = stat()
            if lstat(rootURL.appending(path: path).path, &info) == 0 {
                if path == markerRelativePath, info.st_mode & S_IFMT != S_IFREG {
                    return .invalid(.corruptVersionMarker("Expected a regular file."))
                }
                if (info.st_mode & S_IFMT) == S_IFLNK {
                    return .invalid(.layoutMismatch("Symbolic link at '\(path)' inside the Library."))
                }
            } else if errno != ENOENT {
                return .invalid(.layoutMismatch("Cannot inspect '\(path)' inside the Library."))
            }
        }

        let markerFile = markerURL(at: rootURL)
        let batchesExists = fileManager.fileExists(atPath: rootURL.appending(path: "batches").path)
        let recordsExists = fileManager.fileExists(atPath: rootURL.appending(path: "records").path)
        let indexExists = fileManager.fileExists(atPath: rootURL.appending(path: "index").path)

        if fileManager.fileExists(atPath: markerFile.path) {
            let data: Data
            do {
                data = try Data(contentsOf: markerFile)
            } catch {
                return .invalid(.corruptVersionMarker(error.localizedDescription))
            }
            let marker: LibraryLayoutMarker
            do {
                marker = try JSONDecoder().decode(LibraryLayoutMarker.self, from: data)
            } catch {
                return .invalid(.corruptVersionMarker(error.localizedDescription))
            }

            switch marker.version {
            case LibraryLayoutVersion.v2.rawValue:
                if batchesExists {
                    return .invalid(.mixedLayouts("layout_version is 2, but V1 'batches/' directory exists."))
                }
                if !recordsExists {
                    // The marker is published immediately before the atomic rename.
                    // Only the exact empty staging tree can still finish initialization.
                    if setupPending(at: rootURL, fileManager: fileManager),
                       (try? validatePublishedSetup(at: rootURL, fileManager: fileManager)) != nil {
                        return .uninitialized
                    }
                    return .invalid(.layoutMismatch("layout_version is 2, but 'records/' directory is missing."))
                }
                var isBatchesDir: ObjCBool = false
                let recordsBatchesExists = fileManager.fileExists(
                    atPath: rootURL.appending(path: "records/batches").path,
                    isDirectory: &isBatchesDir
                ) && isBatchesDir.boolValue
                if !recordsBatchesExists {
                    return .invalid(.layoutMismatch("layout_version is 2, but 'records/batches/' directory is missing."))
                }
                var isSamplesDir: ObjCBool = false
                let recordsSamplesExists = fileManager.fileExists(
                    atPath: rootURL.appending(path: "records/samples").path,
                    isDirectory: &isSamplesDir
                ) && isSamplesDir.boolValue
                if !recordsSamplesExists {
                    return .invalid(.layoutMismatch("layout_version is 2, but 'records/samples/' directory is missing."))
                }
                return .v2
            case LibraryLayoutVersion.v1.rawValue:
                if recordsExists {
                    return .invalid(.mixedLayouts("layout_version is 1, but V2 'records/' directory exists."))
                }
                return .v1
            default:
                return .invalid(.unknownVersion(marker.version))
            }
        }

        // No layout_version.json marker on disk.
        if batchesExists && recordsExists {
            return .invalid(.mixedLayouts("Both V1 'batches/' and V2 'records/' directories exist without a layout marker."))
        }
        if recordsExists {
            return .invalid(.missingVersionMarkerForRecords)
        }
        if batchesExists || indexExists {
            return .v1
        }

        return .uninitialized
    }

    static func requireV1ArtifactWriteAllowed(
        rootURL: URL,
        operation: String,
        fileManager: FileManager = .default
    ) throws {
        switch resolve(rootURL: rootURL, fileManager: fileManager) {
        case .v1, .uninitialized:
            return
        case .v2:
            throw LibraryLayoutError.v2UnsupportedOperation(operation)
        case let .invalid(error):
            throw error
        }
    }

    private static let stagingName = ".spinlab-new-records"

    static func setupPending(at root: URL, fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: root.appending(path: stagingName).path)
    }

    private static func validatePublishedSetup(at root: URL, fileManager fm: FileManager) throws {
        let stage = root.appending(path: stagingName)
        for (url, expected) in [(root, [stagingName, "_spinlab"]),
                                (root.appending(path: "_spinlab"), ["layout_version.json"]),
                                (stage, ["batches", "samples"]),
                                (stage.appending(path: "batches"), []),
                                (stage.appending(path: "samples"), [])] {
            guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory,
                  Set(try fm.contentsOfDirectory(atPath: url.path)) == Set(expected) else {
                throw LibraryLayoutError.layoutMismatch("Unexpected files in incomplete Library setup.")
            }
        }
    }

    /// Prepare both record folders before publishing them together. Only our exact empty
    /// staging tree can resume after a crash, never an arbitrary damaged Library.
    static func initializeEmptyRoot(at root: URL, fileManager fm: FileManager) throws {
        let refused = LibraryLayoutError.layoutMismatch("Choose an empty folder to create a Library.")
        let stage = root.appending(path: stagingName)
        let metadata = root.appending(path: "_spinlab")
        func children(_ url: URL) throws -> Set<String> {
            guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw refused
            }
            return Set(try fm.contentsOfDirectory(atPath: url.path))
        }
        let entries = Set(try fm.contentsOfDirectory(atPath: root.path))
        if entries.isEmpty {
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        } else {
            guard entries.contains(stagingName), entries.isSubset(of: [stagingName, "_spinlab"]) else { throw refused }
        }
        let folders = try children(stage)
        guard folders.isSubset(of: ["batches", "samples"]) else { throw refused }
        for name in folders {
            guard try children(stage.appending(path: name)).isEmpty else { throw refused }
        }
        if entries.contains("_spinlab") {
            guard folders.count == 2 else { throw refused }
            let files = try children(metadata)
            if !files.isEmpty {
                let marker = markerURL(at: root)
                guard files == ["layout_version.json"],
                      try fm.attributesOfItem(atPath: marker.path)[.type] as? FileAttributeType == .typeRegular,
                      try JSONDecoder().decode(LibraryLayoutMarker.self, from: Data(contentsOf: marker)).version == 2
                else { throw refused }
            }
        } else {
            for name in ["batches", "samples"] where !folders.contains(name) {
                try fm.createDirectory(at: stage.appending(path: name), withIntermediateDirectories: false)
            }
            try fm.createDirectory(at: metadata, withIntermediateDirectories: false)
        }
        guard Set(try fm.contentsOfDirectory(atPath: root.path)) == [stagingName, "_spinlab"] else { throw refused }
        if try children(metadata).isEmpty { try writeV2Marker(at: root) }
        try fm.moveItem(at: stage, to: root.appending(path: "records"))
    }

    /// The caller already prepared the folder. Never rebuild a lost target.
    static func writeV2Marker(at rootURL: URL) throws {
        let url = markerURL(at: rootURL)
        let encoder = LibraryJSON.encoder(.manifest)
        let data = try encoder.encode(LibraryLayoutMarker(version: LibraryLayoutVersion.v2.rawValue))
        try AtomicFileWriter.writeInExistingDirectory(data, to: url)
    }
}
