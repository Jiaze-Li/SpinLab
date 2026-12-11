import Foundation

/// WP8 — compares the finished V2 copy with the V1 source (design-11 §3.2 "对账标准", §6.2 step 5).
/// Returns every difference found; an empty list is the only way a copy is called complete.
struct MigrationReconciler {
    let scan: V1LibraryScan
    let build: MigrationBuildResult
    let targetRoot: URL
    let service: LibraryAssetService
    let fileManager: FileManager

    init(scan: V1LibraryScan, build: MigrationBuildResult, targetRoot: URL, service: LibraryAssetService, fileManager: FileManager = .default) {
        self.scan = scan
        self.build = build
        self.targetRoot = targetRoot
        self.service = service
        self.fileManager = fileManager
    }

    func differences() throws -> [String] {
        var found: [String] = []
        if case .v2 = LibraryLayoutRouter.resolve(rootURL: targetRoot) {} else { found.append("the copy does not resolve as a V2 Library") }
        for folder in ["batches", "samples"] where fileManager.fileExists(atPath: targetRoot.appending(path: folder).path) {
            found.append("a top-level '\(folder)/' folder exists in the copy")
        }
        found += try records()
        found += libraryFiles()
        found += try sources()
        found += try relations()
        found += indexFollowsRecords()
        return found
    }

    // MARK: Records

    private func records() throws -> [String] {
        var found: [String] = []
        let store = service.libraryStore
        let expectedUIDs = Set(scan.samples.compactMap(\.uid))
        let actualUIDs = Set(try fileManager.contentsOfDirectory(atPath: store.v2SamplesDirectoryURL(targetRoot).path))
        for uid in expectedUIDs.symmetricDifference(actualUIDs).sorted() { found.append("sample UID set differs at \(uid)") }
        var trashedExpected = Set<String>()
        var trashedActual = Set<String>()
        for sample in scan.samples {
            guard let uid = sample.uid, let decoded = sample.sample else { continue }
            if decoded.isTrashed { trashedExpected.insert(uid) }
            let url = store.v2SampleDirectoryURL(targetRoot, sampleUID: uid).appending(path: "sample.json")
            do {
                let data = try Data(contentsOf: url)
                if data != sample.json { found.append("sample.json of \(uid) differs from the source") }
                if try V1LibraryScanner.decoder.decode(LibrarySample.self, from: data).isTrashed { trashedActual.insert(uid) }
            } catch {
                found.append("sample.json of \(uid) cannot be read: \(error.localizedDescription)")
            }
        }
        if trashedExpected != trashedActual { found.append("the Trash set differs") }
        let expectedBatches = Set(scan.batches.compactMap { $0.batch?.id })
        var actualBatches = Set<String>()
        for batch in scan.batches {
            guard let decoded = batch.batch, var expected = batch.object else { continue }
            expected.removeValue(forKey: "sampleKeys")
            let url = store.v2BatchDirectoryURL(targetRoot, batchID: decoded.id).appending(path: "batch.json")
            do {
                let actual = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
                if !NSDictionary(dictionary: actual).isEqual(to: expected) { found.append("batch.json of \(decoded.id) differs beyond the structural remap") }
                actualBatches.insert(decoded.id)
            } catch {
                found.append("batch.json of \(decoded.id) cannot be read: \(error.localizedDescription)")
            }
        }
        if expectedBatches != actualBatches { found.append("the Batch set differs") }
        return found
    }

    private func libraryFiles() -> [String] {
        scan.libraryFiles.compactMap { file in
            do {
                return try Data(contentsOf: targetRoot.appending(path: file.relativePath)) == file.data ? nil : "\(file.relativePath) differs"
            } catch {
                return "\(file.relativePath) cannot be read: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Sources

    private func sources() throws -> [String] {
        var found: [String] = []
        let expected = scan.samples.flatMap { sample in sample.sources.map { (sample, $0) } }
        if expected.count != build.sources.count { found.append("\(expected.count) Source(s) in the source Library, \(build.sources.count) registered") }
        let byPath = Dictionary(uniqueKeysWithValues: build.sources.map { ($0.oldPath, $0) })
        for (sample, source) in expected {
            let oldPath = "\(sample.batchDirectoryName)/\(sample.directoryName)/\(source.relativePath)"
            guard let mapping = byPath[oldPath] else { found.append("no Source for \(oldPath)"); continue }
            guard mapping.sha256 == source.sha256, mapping.sampleUID == sample.uid else { found.append("mapping differs for \(oldPath)"); continue }
            found += try verify(source: source, mapping: mapping, oldPath: oldPath)
        }
        return found
    }

    /// `storage/<id>/payload.bin` of a Source is the original file byte for byte (the standardized output is a
    /// separate Dataset asset), so it must hash to the V1 file's content hash.
    private func verify(source: V1SourceFile, mapping: MigratedSourceMapping, oldPath: String) throws -> [String] {
        let payload = targetRoot.appending(path: "storage/\(mapping.sourceID)/payload.bin")
        var found: [String] = []
        do {
            if try V2BackupTree.sha256Hex(of: payload) != source.sha256 { found.append("stored bytes of \(oldPath) differ") }
        } catch {
            found.append("stored bytes of \(oldPath) cannot be read: \(error.localizedDescription)")
        }
        guard let context = try service.sourceContext(sourceID: mapping.sourceID, rootURL: targetRoot) else {
            return found + ["no context recorded for \(oldPath)"]
        }
        let expectedMTime = source.modified.map { ISO8601DateFormatter().string(from: $0) }
        if context.sourceMTime != expectedMTime { found.append("modification time of \(oldPath) differs") }
        if let sidecar = source.sidecar, !sidecar.resolvedWorkflow.isEmpty, context.workflowID != sidecar.resolvedWorkflow {
            found.append("workflow of \(oldPath) differs")
        }
        if let sidecar = source.sidecar, context.legacyPath != sidecar.sourceFilePath { found.append("recorded original path of \(oldPath) differs") }
        return found
    }

    // MARK: SQLite relations

    private func relations() throws -> [String] {
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: targetRoot, createIfMissing: false, fileManager: fileManager) else {
            return build.sources.isEmpty ? [] : ["the asset database is missing"]
        }
        func count(_ sql: String) throws -> Int { Int(try db.query(sql).first?.int("n") ?? 0) }
        var found: [String] = []
        let sourceCount = try count("SELECT COUNT(*) AS n FROM assets WHERE kind = 'source' AND status = 'ready';")
        if sourceCount != build.sources.count { found.append("\(sourceCount) ready Source(s) in the copy, expected \(build.sources.count)") }
        let notOwnedOnce = try count(
            """
            SELECT COUNT(*) AS n FROM assets a WHERE a.kind = 'source' AND
              (SELECT COUNT(*) FROM sample_asset_links l WHERE l.asset_id = a.asset_id AND l.ownership_status = 'active') <> 1;
            """
        )
        if notOwnedOnce > 0 { found.append("\(notOwnedOnce) Source(s) do not have exactly one Sample") }
        let datasetsWithoutOneSource = try count(
            """
            SELECT COUNT(*) AS n FROM assets a WHERE a.kind = 'dataset' AND
              (SELECT COUNT(*) FROM asset_dependencies d WHERE d.consumer_asset_id = a.asset_id AND d.dependency_kind = 'dataset_source') <> 1;
            """
        )
        if datasetsWithoutOneSource > 0 { found.append("\(datasetsWithoutOneSource) Dataset(s) do not have exactly one Source") }
        if try count("SELECT COUNT(*) AS n FROM asset_operations WHERE state = 'pending';") > 0 { found.append("unfinished asset operations remain") }
        return found
    }

    private func indexFollowsRecords() -> [String] {
        guard let index = service.libraryStore.loadIndex(from: targetRoot) else { return ["the rebuilt index cannot be read"] }
        var found: [String] = []
        if Set(index.samples.compactMap(\.sampleUID)) != Set(scan.samples.compactMap(\.uid)) { found.append("the rebuilt index lists different samples") }
        if Set(index.batches.map(\.id)) != Set(scan.batches.compactMap { $0.batch?.id }) { found.append("the rebuilt index lists different batches") }
        // The index is rebuilt from the records after the Trash bytes are restored, so it must agree on what is in the Trash.
        let trashedInIndex = Set(index.samples.filter(\.isTrashed).compactMap(\.sampleUID))
        let trashedInSource = Set(scan.samples.filter { $0.sample?.isTrashed == true }.compactMap(\.uid))
        if trashedInIndex != trashedInSource { found.append("the rebuilt index disagrees with the source on which samples are in the Trash") }
        return found
    }
}
