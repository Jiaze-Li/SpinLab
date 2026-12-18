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
        /// "emptyMeasurement" (a file of a measurement with no data) or "strayLog" (#638): SpinLab does not keep it.
        var discard: String? = nil
    }

    struct ScannedMeasurement: Equatable {
        var analysisInput: ScannedFile
        var folder: String
        var files: [ScannedFile]
    }

    struct Scan: Equatable {
        var measurements: [ScannedMeasurement]
        var otherFiles: [ScannedFile]
        var fileCount: Int
        /// Folders (and entries) under the input root that could not be read: their content is unknown, so it is
        /// neither planned nor cleaned, and the folders above them are never treated as empty (#592).
        var unreadable: [String] = []
    }

    var probe = InboxAgentFileProbe()

    /// With `discardsEmpty` false (the input folder is inside the personal archive, which is never touched) nothing is
    /// marked for discarding.
    /// With `shallow` true only the root folder and its `details/` folder are read: the run folder of a file dropped on
    /// its own (#655), not a tree.
    func scan(
        inputRoot: URL, supportedExtensions: Set<String>, ignoredExtensions: Set<String>,
        discardsEmpty: Bool = true, shallow: Bool = false
    ) -> Scan {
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
                if shallow, values?.isDirectory == true, name != InboxImportFilterService.fullExportFolderName {
                    enumerator.skipDescendants()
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
                } else {
                    // Several inputs share the folder: only the slim copy named after this input is its own.
                    let inputPath = input.url.standardizedFileURL.path
                    for entry in all where slims.contains(entry.url.standardizedFileURL.path)
                        && InboxImportFilterService.fullExportPath(forSlim: entry.url) == inputPath {
                        var slim = entry
                        slim.role = "slimCopy"
                        files.append(slim)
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
        var scan = Scan(measurements: measurements, otherFiles: others, fileCount: all.count, unreadable: unreadable.sorted())
        if discardsEmpty { Self.markDiscards(&scan, root: root) }
        return scan
    }

    /// #638: a measurement is empty when its analysis input and every PPMS slim copy of it are 0 bytes (a file whose
    /// size is unknown, a cloud placeholder, is never empty); all its files are marked "emptyMeasurement". A `.log` of
    /// no measurement is "strayLog" when no non-empty measurement lies in the same folder. Placeholders are
    /// never marked: they cannot be checked again before they are trashed.
    private static func markDiscards(_ scan: inout Scan, root: URL) {
        func isEmptyData(_ file: ScannedFile) -> Bool { file.state == .local && file.bytes == 0 }
        for index in scan.measurements.indices {
            let m = scan.measurements[index]
            guard isEmptyData(m.analysisInput), m.files.filter({ $0.role == "slimCopy" }).allSatisfy(isEmptyData) else { continue }
            for fileIndex in m.files.indices where m.files[fileIndex].state == .local {
                scan.measurements[index].files[fileIndex].discard = "emptyMeasurement"
            }
            scan.measurements[index].analysisInput.discard = "emptyMeasurement"
        }
        let dataFolders = scan.measurements.filter { $0.analysisInput.discard == nil }.map(\.folder)
        for index in scan.otherFiles.indices {
            let file = scan.otherFiles[index]
            let level = relativePath(of: runFolder(of: file.url), root: root)
            guard file.state == .local, file.url.pathExtension.lowercased() == "log",
                  !dataFolders.contains(level) else { continue }
            scan.otherFiles[index].discard = "strayLog"
        }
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
