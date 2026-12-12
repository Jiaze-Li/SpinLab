import Foundation
import SpinLabDomain

// MARK: - WP8 — read-only scan of a V1 Library
//
// Reads files and nothing else: no `LibraryStore`, no index rebuild, no sidecar normalisation, so
// nothing here can write into the source (design-11 §6.6.2-2). Problems are returned as findings;
// the scan itself never decides what is acceptable.

struct V1SourceFile {
    let url: URL
    /// Path below the sample folder, e.g. `measurements/ahe/run.dat`.
    let relativePath: String
    let sidecar: SpinLabFileSidecar?
    let sidecarProblem: String?
    let size: Int
    let sha256: String
    let modified: Date?
}

struct V1Sample {
    let directoryName: String
    let batchDirectoryName: String
    let json: Data
    let object: [String: Any]?
    let sample: LibrarySample?
    var sources: [V1SourceFile] = []
    /// Sidecars whose measurement file is not there.
    var orphanSidecars: [String] = []
    /// Files of the sample folder that are neither `sample.json` nor a measurement and its sidecar.
    var unregistered: [String] = []
    var uid: String? { sample?.sampleUID }
}

struct V1Batch {
    let directoryName: String
    let object: [String: Any]?
    let batch: LibraryBatch?
    var samples: [V1Sample]
    /// Files of the batch folder that are neither `batch.json` nor under `samples/` (for example the batch edit log).
    var unregistered: [String] = []
}

struct V1LibraryFile {
    let relativePath: String
    let data: Data
}

struct V1LibraryScan {
    let rootURL: URL
    var batches: [V1Batch] = []
    var findings: [PreflightFinding] = []
    /// Byte-for-byte library-level files that are carried over (identity, Result Definitions, condition aliases).
    var libraryFiles: [V1LibraryFile] = []
    /// Top-level entries that are not part of the migrated data (`samples/`, `index/`, other `_spinlab/*`).
    var archivedEntries: [String] = []

    var samples: [V1Sample] { batches.flatMap(\.samples) }
}

struct V1LibraryScanner {
    static let carriedLibraryFiles = ["_spinlab/library_identity.json", "_spinlab/result_definitions.json", "_spinlab/condition_aliases.json"]

    let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func scan(rootURL: URL) -> V1LibraryScan {
        var result = V1LibraryScan(rootURL: rootURL)
        scanBatches(into: &result)
        scanLibraryLevel(into: &result)
        return result
    }

    // MARK: Batches and samples

    private func scanBatches(into scan: inout V1LibraryScan) {
        let batchesURL = scan.rootURL.appending(path: "batches", directoryHint: .isDirectory)
        for entry in children(of: batchesURL, scan: &scan) where isDirectory(entry) {
            if fileManager.fileExists(atPath: entry.appending(path: "batch.json").path) {
                scanBatch(at: entry, into: &scan)
            } else {
                // `batches/<prefix>/<batch>/`: the prefix folder is only a grouping.
                for nested in children(of: entry, scan: &scan) where isDirectory(nested) {
                    scanBatch(at: nested, into: &scan)
                }
            }
        }
        scan.batches.sort { $0.directoryName < $1.directoryName }
    }

    private func scanBatch(at url: URL, into scan: inout V1LibraryScan) {
        let batchJSON = url.appending(path: "batch.json")
        var batch: V1Batch
        do {
            let data = try Data(contentsOf: batchJSON)
            let decoded = try Self.decoder.decode(LibraryBatch.self, from: data)
            batch = V1Batch(
                directoryName: url.lastPathComponent,
                object: try JSONSerialization.jsonObject(with: data) as? [String: Any], batch: decoded, samples: []
            )
        } catch {
            scan.findings.append(Self.unreadable(subject: url.lastPathComponent, file: "batch.json", error: error))
            return
        }
        let samplesURL = url.appending(path: "samples", directoryHint: .isDirectory)
        for sampleDirectory in children(of: samplesURL, scan: &scan) where isDirectory(sampleDirectory) {
            if let sample = scanSample(at: sampleDirectory, batchName: url.lastPathComponent, into: &scan) {
                batch.samples.append(sample)
            }
        }
        batch.samples.sort { $0.directoryName < $1.directoryName }
        for entry in children(of: url, scan: &scan) where entry.lastPathComponent != "batch.json" && entry.lastPathComponent != "samples" {
            batch.unregistered += isDirectory(entry)
                ? relativeFiles(under: entry, prefix: entry.lastPathComponent, scan: &scan)
                : [entry.lastPathComponent]
        }
        batch.unregistered.sort()
        scan.batches.append(batch)
    }

    private func scanSample(at url: URL, batchName: String, into scan: inout V1LibraryScan) -> V1Sample? {
        let sampleJSON = url.appending(path: "sample.json")
        var sample: V1Sample
        do {
            let data = try Data(contentsOf: sampleJSON)
            let decoded = try Self.decoder.decode(LibrarySample.self, from: data)
            sample = V1Sample(
                directoryName: url.lastPathComponent, batchDirectoryName: batchName, json: data,
                object: try JSONSerialization.jsonObject(with: data) as? [String: Any], sample: decoded
            )
        } catch {
            scan.findings.append(Self.unreadable(subject: "\(batchName)/\(url.lastPathComponent)", file: "sample.json", error: error))
            return nil
        }
        let sampleRoot = url.resolvingSymlinksInPath().standardizedFileURL.path
        let measurementsPath = url.appending(path: "measurements", directoryHint: .isDirectory).resolvingSymlinksInPath().standardizedFileURL.path
        var sidecarsSeen = Set<String>()
        var measurementFiles: [URL] = []
        for file in allFiles(under: url, scan: &scan) {
            let path = file.resolvingSymlinksInPath().standardizedFileURL.path
            let relative = String(path.dropFirst(sampleRoot.count + 1))
            if relative == "sample.json" { continue }
            if path.hasPrefix(measurementsPath + "/") {
                if file.lastPathComponent.hasSuffix(".spinlab.json") { sidecarsSeen.insert(path) } else { measurementFiles.append(file) }
            } else {
                sample.unregistered.append(relative)
            }
        }
        var pairedSidecars = Set<String>()
        for file in measurementFiles.sorted(by: { $0.path < $1.path }) {
            let sidecarURL = URL(fileURLWithPath: file.path + ".spinlab.json")
            let sidecarPath = sidecarURL.resolvingSymlinksInPath().standardizedFileURL.path
            if sidecarsSeen.contains(sidecarPath) { pairedSidecars.insert(sidecarPath) }
            switch source(for: file, sidecarURL: sidecarsSeen.contains(sidecarPath) ? sidecarURL : nil, sampleRoot: sampleRoot) {
            case let .success(found): sample.sources.append(found)
            case let .failure(problem):
                scan.findings.append(PreflightFinding(
                    id: "P7:unreadable:\(batchName)/\(url.lastPathComponent)/\(file.lastPathComponent)", check: "P7", severity: .blocking,
                    subject: "\(batchName)/\(url.lastPathComponent)/\(file.lastPathComponent)",
                    detail: "An original file cannot be read (\(problem.localizedDescription)); it is never guessed or skipped."
                ))
            }
        }
        sample.orphanSidecars = sidecarsSeen.subtracting(pairedSidecars).map { String($0.dropFirst(sampleRoot.count + 1)) }.sorted()
        sample.unregistered.sort()
        return sample
    }

    private func source(for file: URL, sidecarURL: URL?, sampleRoot: String) -> Result<V1SourceFile, Error> {
        do {
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            var sidecar: SpinLabFileSidecar?
            var problem: String?
            if let sidecarURL {
                switch LibrarySidecarReader().loadSidecar(at: sidecarURL) {
                case let .success(loaded): sidecar = loaded
                case let .failure(error): problem = "sidecar unreadable (\(error))"
                }
            }
            let resolved = file.resolvingSymlinksInPath().standardizedFileURL.path
            return .success(V1SourceFile(
                url: file, relativePath: String(resolved.dropFirst(sampleRoot.count + 1)), sidecar: sidecar,
                sidecarProblem: problem, size: values.fileSize ?? 0, sha256: try V2BackupTree.sha256Hex(of: file),
                modified: values.contentModificationDate
            ))
        } catch {
            return .failure(error)
        }
    }

    // MARK: Library level

    private func scanLibraryLevel(into scan: inout V1LibraryScan) {
        for relative in V1LibraryScanner.carriedLibraryFiles {
            let url = scan.rootURL.appending(path: relative)
            guard fileManager.fileExists(atPath: url.path) else { continue }
            do {
                scan.libraryFiles.append(V1LibraryFile(relativePath: relative, data: try Data(contentsOf: url)))
            } catch {
                scan.findings.append(Self.unreadable(subject: "library", file: relative, error: error))
            }
        }
        let carried = Set(V1LibraryScanner.carriedLibraryFiles)
        for entry in children(of: scan.rootURL, scan: &scan) where entry.lastPathComponent != "batches" {
            if entry.lastPathComponent == "_spinlab" {
                for inner in children(of: entry, scan: &scan) where !carried.contains("_spinlab/" + inner.lastPathComponent) {
                    scan.archivedEntries.append("_spinlab/" + inner.lastPathComponent)
                }
            } else {
                scan.archivedEntries.append(entry.lastPathComponent)
            }
        }
        scan.archivedEntries.sort()
    }

    // MARK: File system helpers (failures become findings)

    private func children(of url: URL, scan: inout V1LibraryScan) -> [URL] {
        guard fileManager.fileExists(atPath: url.path) else { return [] }
        do {
            return try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
                .filter { $0.lastPathComponent != ".DS_Store" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            scan.findings.append(PreflightFinding(
                id: "P5:unlistable:\(url.lastPathComponent)", check: "P5", severity: .blocking, subject: url.lastPathComponent,
                detail: "A folder cannot be listed: \(error.localizedDescription)"
            ))
            return []
        }
    }

    private func allFiles(under url: URL, scan: inout V1LibraryScan) -> [URL] {
        var files: [URL] = []
        for entry in children(of: url, scan: &scan) {
            if isDirectory(entry) { files += allFiles(under: entry, scan: &scan) } else { files.append(entry) }
        }
        return files
    }

    /// File paths below `url`, relative to the folder that holds it (`prefix` is the name of `url` itself).
    private func relativeFiles(under url: URL, prefix: String, scan: inout V1LibraryScan) -> [String] {
        var names: [String] = []
        for entry in children(of: url, scan: &scan) {
            let name = prefix + "/" + entry.lastPathComponent
            if isDirectory(entry) { names += relativeFiles(under: entry, prefix: name, scan: &scan) } else { names.append(name) }
        }
        return names
    }

    private func isDirectory(_ url: URL) -> Bool {
        var flag: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &flag) && flag.boolValue
    }

    private static func unreadable(subject: String, file: String, error: Error) -> PreflightFinding {
        PreflightFinding(
            id: "P5:unreadable:\(subject)/\(file)", check: "P5", severity: .blocking, subject: subject,
            detail: "\(file) cannot be read or decoded (\(error.localizedDescription)); it is never repaired or skipped."
        )
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// The digest and manifest of every file of a Library folder, so "the source did not change" is a comparison.
struct V1TreeDigest: Codable, Equatable {
    struct Entry: Codable, Equatable { var path: String; var size: Int; var sha256: String }
    var digest: String
    var entries: [Entry]

    static func compute(rootURL: URL, fileManager: FileManager = .default) throws -> V1TreeDigest {
        guard let enumerator = fileManager.enumerator(
            at: rootURL.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: []
        ) else { throw MigrationError.sourceNotV1("the folder cannot be read") }
        let rootPath = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        var entries: [Entry] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, url.lastPathComponent != ".DS_Store" else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(rootPath.count + 1))
            entries.append(Entry(path: relative, size: values.fileSize ?? 0, sha256: try V2BackupTree.sha256Hex(of: url)))
        }
        entries.sort { $0.path < $1.path }
        let text = entries.map { "\($0.path)|\($0.size)|\($0.sha256)" }.joined(separator: "\n")
        return V1TreeDigest(digest: AssetHashing.sha256Hex(Data(text.utf8)), entries: entries)
    }

    /// Paths that were added, removed or changed since `baseline`.
    func differences(from baseline: V1TreeDigest) -> [String] {
        let old = Dictionary(uniqueKeysWithValues: baseline.entries.map { ($0.path, $0) })
        let new = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0) })
        return Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }.sorted()
    }
}
