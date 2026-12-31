import Foundation
import SpinLabCore

/// The measurement data that a backup leaves out, and how a restore brings it back.
///
/// Two kinds of file hold measurement data: the stored copy of an original file (Source) and the numbers of a
/// standard table or map made from it (Dataset). The personal archive has the first, and SpinLab makes the second
/// again from it. A file is left out only when that was shown for exactly its bytes. Everything else, such as an
/// original that is in no archive folder, stays in the backup. The JSON beside the data (columns, units, mapping,
/// confirmed context) is always in the backup.
struct V2BackupMeasurementData {
    let archiveFolders: [URL]
    let fileManager: FileManager

    // MARK: Backup

    /// The files of `rootURL` that a restore can bring back. The archive is read each time. A Dataset that an
    /// `earlier` backup by the same SpinLab made again is not made again: the same Source gives the same values.
    func recoverable(in rootURL: URL, earlier: [V2BackupFileEntry]) throws -> [V2BackupFileEntry] {
        let assets = try V2BackupRegisteredAsset.ready(in: rootURL)
        let originals = assets.filter { $0.kind == "source" }.flatMap(\.dataFiles)
        let copies = try archiveCopies(of: originals)
        var result: [V2BackupFileEntry] = originals.compactMap { file in
            copies[file.sha256].map { V2BackupFileEntry(path: file.path, size: file.size, sha256: file.sha256, archivePath: $0.path) }
        }
        let known = Set(earlier)
        result += assets.filter { $0.kind == "dataset" }.flatMap(\.dataFiles).filter(known.contains)
        try remakeDatasets(assets, in: rootURL, where: { !known.contains($0) }) { files, remade in
            result += files.filter { remade[$0.sha256] != nil }
        }
        return result
    }

    // MARK: Restore

    /// Writes the files that the backup left out into the restored Library. Returns those it could not bring back.
    func putBack(_ leftOut: [V2BackupFileEntry], in rootURL: URL) throws -> [V2BackupFileEntry] {
        var missing: [V2BackupFileEntry] = []
        let originals = leftOut.filter { $0.archivePath != nil }
        let copies = try archiveCopies(of: originals)
        for file in originals {
            // The bytes are written, not the file copied: a locked archive's access rules must not come along.
            guard let copy = copies[file.sha256] else { missing.append(file); continue }
            let bytes = try Data(contentsOf: copy)
            guard AssetHashing.sha256Hex(bytes) == file.sha256 else { missing.append(file); continue }
            try AtomicFileWriter.writeInExistingDirectory(bytes, to: rootURL.appending(path: file.path))
        }
        let wanted = Set(leftOut.map(\.path))
        try remakeDatasets(try V2BackupRegisteredAsset.ready(in: rootURL), in: rootURL, where: { wanted.contains($0.path) }) { files, remade in
            for file in files {
                guard let bytes = remade[file.sha256] else { missing.append(file); continue }
                try AtomicFileWriter.writeInExistingDirectory(bytes, to: rootURL.appending(path: file.path))
            }
        }
        return missing
    }

    // MARK: Archive

    /// A file of the archive folders for each wanted content, by SHA-256. Only files of a wanted size are read.
    private func archiveCopies(of wanted: [V2BackupFileEntry]) throws -> [String: URL] {
        var open = Dictionary(grouping: wanted, by: \.size).mapValues { Set($0.map(\.sha256)) }
        var found: [String: URL] = [:]
        for folder in archiveFolders where !open.isEmpty {
            var problem: Error?
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  let files = fileManager.enumerator(
                      at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles],
                      errorHandler: { _, error in problem = error; return false }
                  ) else { throw V2BackupError.incomplete("the archive folder '\(folder.path)' cannot be read") }
            for case let url as URL in files {
                // A backup kept inside an archive folder is not the archive: it is deleted when newer ones exist.
                if LibraryV2BackupService.isSnapshotName(url.lastPathComponent) { files.skipDescendants(); continue }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, let hashes = open[size] else { continue }
                do {
                    let hash = try V2BackupTree.sha256Hex(of: url)
                    guard hashes.contains(hash) else { continue }
                    found[hash] = url
                    open[size] = hashes.count > 1 ? hashes.subtracting([hash]) : nil
                } catch {
                    continue // failure-handled: a file that cannot be read counts as not archived, so its content is kept or reported missing
                }
            }
            if let problem {
                throw V2BackupError.incomplete("the archive folder '\(folder.path)' cannot be read: \(problem.localizedDescription)")
            }
        }
        return found
    }

    // MARK: Remaking Dataset values

    /// Calls `body` once for each Source that has Dataset files `isWanted`, with those files and the contents that
    /// SpinLab makes from the Source, by SHA-256. One Source at a time, so only one file's data is in memory.
    private func remakeDatasets(
        _ assets: [V2BackupRegisteredAsset], in rootURL: URL, where isWanted: (V2BackupFileEntry) -> Bool,
        _ body: ([V2BackupFileEntry], [String: Data]) throws -> Void
    ) throws {
        let datasets = Dictionary(grouping: assets.filter { $0.kind == "dataset" && $0.dataFiles.contains(where: isWanted) }) { $0.sourceID ?? "" }
        for source in assets where source.kind == "source" {
            guard let group = datasets[source.id] else { continue }
            try autoreleasepool {
                try body(group.flatMap(\.dataFiles).filter(isWanted), remake(group, from: source, in: rootURL))
            }
        }
    }

    private func remake(_ datasets: [V2BackupRegisteredAsset], from source: V2BackupRegisteredAsset, in rootURL: URL) -> [String: Data] {
        guard let original = source.dataFiles.first,
              let adapter = StandardizationAdapterRegistry.adapter(fileName: source.fileName, confirmedWorkflowID: nil) else { return [:] }
        var remade: [String: Data] = [:]
        // The runs of one file come out together, so a sibling often has what the next Dataset needs.
        for dataset in datasets where !dataset.dataFiles.allSatisfy({ remade[$0.sha256] != nil }) {
            do {
                let bytes = try Data(contentsOf: rootURL.appending(path: original.path))
                guard AssetHashing.sha256Hex(bytes) == original.sha256 else { return remade }
                for content in try contents(of: dataset, adapter: adapter, bytes: bytes, fileName: source.fileName, in: rootURL) {
                    for file in content.files { remade[AssetHashing.sha256Hex(file.data)] = file.data }
                }
            } catch {
                continue // failure-handled: what cannot be made again stays in the backup, or the restore reports it missing
            }
        }
        return remade
    }

    /// A mapped table is made with the mapping and the confirmed context that its own JSON recorded, never with today's rules.
    private func contents(
        of dataset: V2BackupRegisteredAsset, adapter: any AssetStandardizationAdapter, bytes: Data, fileName: String, in rootURL: URL
    ) throws -> [StandardizedDatasetContent] {
        if dataset.format == MeasurementTableCodec.format, let loader = adapter as? any MeasurementTableLoadingAdapter {
            let columns = try Data(contentsOf: rootURL.appending(path: "\(dataset.folder)/\(MeasurementTableCodec.columnsFile)"))
            if try MeasurementTableCodec.storedVersion(files: [MeasurementTableCodec.columnsFile: columns]) == MeasurementTableCodec.mappedCodecVersion {
                let stored = try JSONDecoder().decode(MeasurementTableCodec.StoredMappedTable.self, from: columns)
                let recorded = stored.effectiveContextSnapshot
                var context = MeasurementMappingContext(record: nil, effectiveChannels: recorded.effectiveChannels)
                context.workflowID = recorded.workflowID
                context.conditions = recorded.conditions
                return try MeasurementStandardizer.standardizeAll(
                    measurement: loader.load(sourceBytes: bytes, originalFileName: fileName),
                    profile: JSONDecoder().decode(MeasurementMappingProfile.self, from: Data(stored.mappingProvenance.profileSnapshotJSON.utf8)),
                    context: context, appliedAt: stored.mappingProvenance.appliedAt
                ).map { try $0.item().content }
            }
        }
        return try adapter.standardize(sourceBytes: bytes, originalFileName: fileName).map(\.content)
    }
}

/// One ready asset as the asset database registers it, read without changing the database.
struct V2BackupRegisteredAsset {
    let id: String
    let kind: String
    let format: String
    /// Its folder, relative to the Library.
    let folder: String
    /// The name of a Source's original file.
    let fileName: String
    /// The Source a Dataset was made from.
    let sourceID: String?
    let files: [V2BackupFileEntry]

    /// The files with measurement data. Plots and photos have none: they exist nowhere else.
    var dataFiles: [V2BackupFileEntry] {
        ["source", "dataset"].contains(kind) ? files.filter { $0.path.hasSuffix(".bin") } : []
    }

    static func ready(in rootURL: URL) throws -> [V2BackupRegisteredAsset] {
        let database = LibraryAssetDatabase.databaseURL(rootURL: rootURL)
        guard FileManager.default.fileExists(atPath: database.path) else { return [] }
        return try V2BackupSQLite.query(at: database, sql: """
            SELECT a.asset_id, a.kind, a.format, a.storage_rel_path, a.original_filename, d.upstream_asset_id, a.files_json
            FROM assets a LEFT JOIN asset_dependencies d ON d.consumer_asset_id = a.asset_id AND d.dependency_kind = 'dataset_source'
            WHERE a.status = 'ready' ORDER BY a.asset_id;
            """).map { row in
            guard let id = row[0], let kind = row[1], let format = row[2], let folder = row[3] else {
                throw LibraryAssetError.databaseCorrupt("an asset row is unreadable")
            }
            return V2BackupRegisteredAsset(
                id: id, kind: kind, format: format, folder: folder, fileName: row[4] ?? "", sourceID: row[5],
                files: try AssetFileEntry.decodeList(row[6]).map {
                    V2BackupFileEntry(path: "\(folder)/\($0.name)", size: $0.size, sha256: $0.sha256)
                }
            )
        }
    }
}
