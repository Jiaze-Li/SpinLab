import Foundation

/// Where a file that belongs to no single measurement goes in the personal archive (#576).
///
/// It follows the nearest rule of `specs/01_PRODUCT_RULES.md`: the nearest folder level, from the file's own folder
/// upwards, that holds measurements decides. When all of them go to one archive folder, the file goes there too, keeping
/// its name and its path below that level; a level that is a measurement's own instrument folder is kept the same way
/// the measurement keeps it (`3w/PN999 110/0deg/PPMS_<time>/x.log`). When they go to different folders, or one has no
/// destination yet, the file has none: it stays in the input folder, with the reason. It is never placed at the archive
/// root in the input's own layout, unless that layout already is the archive's (`isArchiveLayout`).
struct InboxAgentOtherFilePlacement {
    /// The other files, each with its archive path where it has one.
    var files: [InboxAgentPreview.FileEntry]
    /// Input path → why it has no archive destination.
    var unplaced: [String: String]

    static func place(
        _ files: [InboxAgentPreview.FileEntry], measurements: [InboxAgentPreview.Measurement], archiveState: String
    ) -> Self {
        guard archiveState == "given" else { return .init(files: files, unplaced: [:]) }
        var placed: [InboxAgentPreview.FileEntry] = []
        var unplaced: [String: String] = [:]
        for file in files {
            var entry = file
            switch destination(of: file.path, measurements: measurements) {
            case let .success(path): entry.archivePath = path
            case let .failure(reason): unplaced[file.path] = reason.text
            }
            placed.append(entry)
        }
        // Two input files that would land on one archive path (the file system may ignore case) are never placed: the
        // second would only meet the first there.
        let measurementTargets = Set(measurements.flatMap(\.files).filter { $0.archivePath != nil }.map { $0.archivedAs.lowercased() })
        var byTarget: [String: [String]] = [:]
        for file in placed where unplaced[file.path] == nil {
            byTarget[file.archivedAs.lowercased(), default: []].append(file.path)
        }
        for (target, paths) in byTarget where paths.count > 1 || measurementTargets.contains(target) {
            for path in paths {
                unplaced[path] = "Another input file would go to the same archive path, so this file's place cannot be told. It stays in the input folder."
            }
        }
        placed = placed.map { file in
            var entry = file
            if unplaced[file.path] != nil { entry.archivePath = nil }
            return entry
        }
        return .init(files: placed, unplaced: unplaced)
    }

    struct NoDestination: Error {
        var text: String
    }

    /// The archive path of one other file, or why it has none.
    static func destination(of path: String, measurements: [InboxAgentPreview.Measurement]) -> Result<String, NoDestination> {
        var level = parentFolder(of: path)
        var result: Result<String, NoDestination> = .failure(.init(
            text: "No measurement is in its folder or in a folder above it, so it has no archive destination. It stays in the input folder."
        ))
        while true {
            let below = measurements.filter { isWithin($0.folder, level: level) }
            if !below.isEmpty {
                result = destination(of: path, level: level, measurements: below)
                break
            }
            if level == "." { break }
            level = parentFolder(of: level)
        }
        if case .failure = result, isArchiveLayout(path, measurements: measurements) { return .success(path) }
        return result
    }

    /// True when the input is already laid out as `<type>/<batch face>/…` (an earlier staging): the file's first two
    /// folders are, exactly, the type folder and batch face of every measurement below them, and each of those has a
    /// destination. Such a file keeps its input path in the archive, as it did before the nearest rule.
    static func isArchiveLayout(_ path: String, measurements: [InboxAgentPreview.Measurement]) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 3 else { return false }
        let prefix = parts[0] + "/" + parts[1]
        let below = measurements.filter { isWithin($0.folder, level: prefix) }
        return !below.isEmpty && below.allSatisfy { m in
            guard let destination = m.personalArchive.destination else { return false }
            return destination.split(separator: "/").prefix(2).map(String.init) == [parts[0], parts[1]]
        }
    }

    private static func destination(
        of path: String, level: String, measurements: [InboxAgentPreview.Measurement]
    ) -> Result<String, NoDestination> {
        let place = level == "." ? "the input folder" : level
        let destinations = measurements.map(\.personalArchive.destination)
        guard destinations.allSatisfy({ $0 != nil }) else {
            return .failure(.init(text: "A measurement in \(place) has no archive destination yet, so this file has none either. It stays in the input folder."))
        }
        let distinct = Set(destinations.compactMap { $0 })
        guard distinct.count == 1, let destination = distinct.first else {
            return .failure(.init(text: "The measurements in \(place) go to different archive folders (\(distinct.sorted().joined(separator: ", "))), so this file's place cannot be told. It stays in the input folder."))
        }
        if measurements.contains(where: { $0.folder == level }) {
            // The level is a measurement's own instrument folder: kept exactly as the measurement keeps it.
            return .success(InboxAgentPreviewService.placedPath(of: path, folder: level, destination: destination))
        }
        let relative = level == "." ? path : String(path.dropFirst(level.count + 1))
        return .success(destination + "/" + relative)
    }

    static func parentFolder(of path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count <= 1 ? "." : parts.dropLast().joined(separator: "/")
    }

    static func isWithin(_ folder: String, level: String) -> Bool {
        level == "." || folder == level || folder.hasPrefix(level + "/")
    }
}
