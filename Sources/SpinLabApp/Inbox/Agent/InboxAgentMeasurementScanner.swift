import Foundation

/// Whether a file's bytes are on this Mac. A cloud placeholder (OneDrive, iCloud Drive) is reported,
/// never read: reading it would start a download, and an undownloaded file is not a missing file.
struct InboxAgentFileProbe {
    enum State: String {
        case local
        case notDownloaded
        case unreadable
    }

    var state: (URL) -> State = InboxAgentFileProbe.liveState

    /// `SF_DATALESS`: the File Provider has the name and size but not the content.
    private static let datalessFlag: UInt32 = 0x4000_0000

    static func liveState(_ url: URL) -> State {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .unreadable }
        if UInt32(info.st_flags) & datalessFlag != 0 { return .notDownloaded }
        return access(url.path, R_OK) == 0 ? .local : .unreadable
    }
}

/// Groups the files under an input folder into measurements without reading their content.
/// One measurement is one analysis input (the file the Inbox would import) and the other files of
/// its instrument run folder. The analysis inputs are exactly the ones the Inbox page picks for the
/// same folder (same extensions, same PPMS slim/full pairing).
struct InboxAgentMeasurementScanner {
    struct ScannedFile: Equatable {
        var url: URL
        var relativePath: String
        var role: String
        var bytes: Int64?
        var state: InboxAgentFileProbe.State
    }

    struct ScannedMeasurement: Equatable {
        var analysisInput: ScannedFile
        var folder: String
        var files: [ScannedFile]
    }

    /// A file SpinLab does not keep (#638): a file of a measurement with no data, or a log with no measurement.
    struct DiscardedFile: Equatable {
        var file: ScannedFile
        /// "emptyMeasurement" or "strayLog".
        var reason: String
        /// With "emptyMeasurement": the empty measurement's analysis input (input-relative path).
        var measurement: String?
    }

    struct Scan: Equatable {
        var measurements: [ScannedMeasurement]
        var otherFiles: [ScannedFile]
        var fileCount: Int
        /// Folders (and entries) under the input root that could not be read: their content is unknown, so it is
        /// neither planned nor cleaned, and the folders above them are never treated as empty (#592).
        var unreadable: [String] = []
        /// Files of empty measurements and stray logs, taken out of `measurements` and `otherFiles`.
        var discarded: [DiscardedFile] = []
    }

    var probe = InboxAgentFileProbe()

    /// With `discardsEmpty` false (the input folder is inside the personal archive, which is never touched) nothing is
    /// taken out: an empty measurement stays a measurement and a stray log stays an other file.
    func scan(inputRoot: URL, supportedExtensions: Set<String>, ignoredExtensions: Set<String>, discardsEmpty: Bool = true) -> Scan {
        let root = inputRoot.standardizedFileURL.resolvingSymlinksInPath()
        // An input folder an earlier cleaning run removed holds nothing, and is not an unreadable folder.
        guard FileManager.default.fileExists(atPath: root.path) else { return Scan(measurements: [], otherFiles: [], fileCount: 0) }
        var all: [ScannedFile] = []
        var unreadable = Set<String>()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        // An entry the enumerator cannot open is reported, never skipped in silence.
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: []) { url, _ in
            let path = Self.relativePath(of: url, root: root)
            if path != "." { unreadable.insert(path) }
            return true
        }
        if let enumerator {
            for case let url as URL in enumerator {
                let name = url.lastPathComponent
                let values = try? url.resourceValues(forKeys: Set(keys))
                if values?.isDirectory == true, values?.isSymbolicLink != true, !name.hasPrefix("."),
                   access(url.path, R_OK | X_OK) != 0 {
                    unreadable.insert(Self.relativePath(of: url, root: root))
                    enumerator.skipDescendants()
                    continue
                }
                if name.hasPrefix(".") {
                    // `.name.csv.icloud` is how iCloud Drive shows a file it has not downloaded.
                    if values?.isRegularFile == true, let shown = Self.iCloudStubName(name) {
                        let visible = url.deletingLastPathComponent().appending(path: shown, directoryHint: .notDirectory)
                        // A folder that happens to carry a file's name is never a measurement.
                        var isFolder: ObjCBool = false
                        if FileManager.default.fileExists(atPath: visible.path, isDirectory: &isFolder), isFolder.boolValue { continue }
                        all.append(file(visible, root: root, bytes: nil, state: .notDownloaded))
                    }
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { enumerator.skipDescendants() }
                    continue
                }
                guard values?.isRegularFile == true else { continue }
                all.append(file(url, root: root, bytes: values?.fileSize.map { Int64($0) }, state: probe.state(url)))
            }
        }
        all.sort { $0.relativePath < $1.relativePath }

        func isMeasurementFile(_ url: URL) -> Bool {
            let ext = url.pathExtension.lowercased()
            return !ext.isEmpty && !ignoredExtensions.contains(ext) && supportedExtensions.contains(ext)
        }
        let candidates = all.filter { isMeasurementFile($0.url) }.map(\.url)
        let inputs = Set(InboxImportFilterService.droppingSlimCopiesOfFullExports(candidates).map(\.standardizedFileURL.path))
        let slims = Set(candidates.map(\.standardizedFileURL.path)).subtracting(inputs)

        var inputsByRunFolder: [String: [ScannedFile]] = [:]
        for entry in all where inputs.contains(entry.url.standardizedFileURL.path) {
            inputsByRunFolder[Self.runFolder(of: entry.url).path, default: []].append(entry)
        }
        var measurements: [ScannedMeasurement] = []
        var claimed = Set<String>()
        for (folderPath, folderInputs) in inputsByRunFolder {
            for input in folderInputs {
                var analysis = input
                analysis.role = "analysisInput"
                var files = [analysis]
                claimed.insert(input.url.standardizedFileURL.path)
                if folderInputs.count == 1 {
                    for entry in all where Self.runFolder(of: entry.url).path == folderPath
                        && !inputs.contains(entry.url.standardizedFileURL.path) {
                        var companion = entry
                        companion.role = slims.contains(entry.url.standardizedFileURL.path) ? "slimCopy" : "companion"
                        files.append(companion)
                        claimed.insert(entry.url.standardizedFileURL.path)
                    }
                }
                measurements.append(.init(
                    analysisInput: analysis,
                    folder: Self.relativePath(of: URL(fileURLWithPath: folderPath, isDirectory: true), root: root),
                    files: files.sorted { $0.relativePath < $1.relativePath }
                ))
            }
        }
        measurements.sort { $0.analysisInput.relativePath < $1.analysisInput.relativePath }
        let others = all.filter { !claimed.contains($0.url.standardizedFileURL.path) }.map { entry -> ScannedFile in
            var other = entry
            other.role = slims.contains(entry.url.standardizedFileURL.path) ? "slimCopy" : "other"
            return other
        }
        let scan = Scan(measurements: measurements, otherFiles: others, fileCount: all.count, unreadable: unreadable.sorted())
        guard discardsEmpty else { return scan }
        let sizes = Dictionary(all.map { ($0.url.standardizedFileURL.path, $0.state == .local ? $0.bytes : nil) }, uniquingKeysWith: { a, _ in a })
        let empties = InboxEmptyMeasurementRule.emptyMeasurements(candidates: candidates) { sizes[$0.standardizedFileURL.path] ?? nil }
        return discarding(empties, from: scan, root: root)
    }

    /// Takes the files of the empty measurements and the stray logs out of the scan (#638). Local files only: a file
    /// whose bytes are not on this Mac cannot be checked again before it is trashed, so it is left as an other file.
    private func discarding(_ empties: [InboxEmptyMeasurementRule.EmptyMeasurement], from scan: Scan, root: URL) -> Scan {
        var scan = scan
        let emptyInputs = Dictionary(empties.map { ($0.input.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
        var slimOwner: [String: String] = [:]
        for empty in empties {
            for slim in empty.slimCopies { slimOwner[slim.standardizedFileURL.path] = Self.relativePath(of: empty.input, root: root) }
        }
        var kept: [ScannedMeasurement] = []
        for measurement in scan.measurements {
            guard emptyInputs[measurement.analysisInput.url.standardizedFileURL.path] != nil else { kept.append(measurement); continue }
            for file in measurement.files {
                if file.state == .local {
                    scan.discarded.append(.init(file: file, reason: "emptyMeasurement", measurement: measurement.analysisInput.relativePath))
                } else {
                    var other = file
                    other.role = "other"
                    scan.otherFiles.append(other)
                }
            }
        }
        scan.measurements = kept
        // A slim copy of an empty measurement that is not among its files (several inputs share the folder).
        var others: [ScannedFile] = []
        for file in scan.otherFiles {
            if file.state == .local, let owner = slimOwner[file.url.standardizedFileURL.path] {
                scan.discarded.append(.init(file: file, reason: "emptyMeasurement", measurement: owner))
            } else {
                others.append(file)
            }
        }
        // A log keeps today's placement (#576) while a non-empty measurement lies in its folder or below it.
        let foldersWithData = kept.map(\.folder)
        scan.otherFiles = others.filter { file in
            let level = Self.relativePath(of: Self.runFolder(of: file.url), root: root)
            guard file.state == .local, InboxEmptyMeasurementRule.isLog(file.url),
                  !foldersWithData.contains(where: { InboxAgentOtherFilePlacement.isWithin($0, level: level) }) else { return true }
            scan.discarded.append(.init(file: file, reason: "strayLog", measurement: nil))
            return false
        }
        scan.discarded.sort { $0.file.relativePath < $1.file.relativePath }
        return scan
    }

    /// The instrument run folder of a file: its folder, or the folder above `details/` (PPMS).
    static func runFolder(of url: URL) -> URL {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        if parent.lastPathComponent == InboxImportFilterService.fullExportFolderName {
            return parent.deletingLastPathComponent().standardizedFileURL
        }
        return parent
    }

    static func relativePath(of url: URL, root: URL) -> String {
        // Resolve the folder, not the file: a file iCloud has not downloaded does not exist under its
        // shown name, and Foundation leaves a path it cannot find unresolved (/var vs /private/var).
        let standardized = url.standardizedFileURL
        let path = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
            .appending(path: standardized.lastPathComponent, directoryHint: .notDirectory).path
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard path != rootPath else { return "." }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : url.lastPathComponent
    }

    static func iCloudStubName(_ hiddenName: String) -> String? {
        guard hiddenName.hasPrefix("."), hiddenName.hasSuffix(".icloud"), hiddenName.count > ".x.icloud".count - 1 else { return nil }
        let shown = String(hiddenName.dropFirst().dropLast(".icloud".count))
        return shown.isEmpty ? nil : shown
    }

    private func file(_ url: URL, root: URL, bytes: Int64?, state: InboxAgentFileProbe.State) -> ScannedFile {
        ScannedFile(url: url, relativePath: Self.relativePath(of: url, root: root), role: "other", bytes: bytes, state: state)
    }
}
