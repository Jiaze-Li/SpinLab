import Foundation
import SpinLabCore
import SpinLabDomain

/// WP8 — builds the V2 copy from a scan of the V1 source (design-11 §6.6.2 items 3–4).
///
/// Order: sentinel, folders, marker, Batch and Sample records (so identities exist), then one
/// `ingestAsset` per Source through the existing ingest service with a deterministic `operationID`.
/// An interrupted copy is never repaired in place: the next run deletes it (sentinel last) and
/// builds again, which the deterministic operation IDs make converge to the same result.
final class V2LibraryBuilder {
    let scan: V1LibraryScan
    let targetRoot: URL
    let service: LibraryAssetService
    let dispositions: ThreeOmegaDispositionList?
    let fileManager: FileManager
    var faultHook: ((MigrationFaultPoint) throws -> Void)?

    private var libraryStore: LibraryStore { service.libraryStore }

    init(
        scan: V1LibraryScan, targetRoot: URL, service: LibraryAssetService,
        dispositions: ThreeOmegaDispositionList?, fileManager: FileManager = .default
    ) {
        self.scan = scan
        self.targetRoot = targetRoot
        self.service = service
        self.dispositions = dispositions
        self.fileManager = fileManager
    }

    private func fault(_ point: MigrationFaultPoint) throws { try faultHook?(point) }

    // MARK: Target

    /// An empty or absent target is used as it is; a target holding an unfinished copy of the same
    /// migration is wiped (sentinel last); anything else is refused.
    func prepareTarget(sentinel: MigrationSentinel) throws {
        try LibraryWriteLease.shared.ensureWritable(targetRoot)
        if fileManager.fileExists(atPath: targetRoot.path) {
            let entries = try fileManager.contentsOfDirectory(atPath: targetRoot.path).filter { $0 != ".DS_Store" }
            if !entries.isEmpty {
                guard let existing = try MigrationMarkers.read(MigrationSentinel.self, at: MigrationMarkers.sentinelURL(targetRoot), fileManager: fileManager) else {
                    throw MigrationError.targetNotEmpty(targetRoot.path)
                }
                guard existing.migrationID == sentinel.migrationID else { throw MigrationError.targetBelongsToOtherMigration(existing.migrationID) }
                try wipeKeepingSentinel()
            }
        }
        try fileManager.createDirectory(at: targetRoot, withIntermediateDirectories: true)
        try MigrationMarkers.write(sentinel, to: MigrationMarkers.sentinelURL(targetRoot), fileManager: fileManager)
        try fault(.afterSentinel)
    }

    private func wipeKeepingSentinel() throws {
        let sentinel = MigrationMarkers.sentinelURL(targetRoot).standardizedFileURL.path
        var removed = 0
        func remove(_ url: URL) throws {
            try fileManager.removeItem(at: url)
            removed += 1
            if removed == 1 { try fault(.duringWipe) }
        }
        for entry in try fileManager.contentsOfDirectory(at: targetRoot, includingPropertiesForKeys: nil) where entry.lastPathComponent != "_spinlab" {
            try remove(entry)
        }
        let internalFolder = targetRoot.appending(path: "_spinlab", directoryHint: .isDirectory)
        for entry in try fileManager.contentsOfDirectory(at: internalFolder, includingPropertiesForKeys: nil)
        where entry.standardizedFileURL.path != sentinel {
            try remove(entry)
        }
    }

    // MARK: Build

    func build() throws -> MigrationBuildResult {
        try LibraryWriteLease.shared.ensureWritable(targetRoot)
        try fileManager.createDirectory(at: libraryStore.indexDirectoryURL(targetRoot), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: libraryStore.v2BatchesDirectoryURL(targetRoot), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: libraryStore.v2SamplesDirectoryURL(targetRoot), withIntermediateDirectories: true)
        try fault(.afterDirectories)
        try LibraryLayoutRouter.writeV2Marker(at: targetRoot, fileManager: fileManager)
        try fault(.afterMarker)

        for file in scan.libraryFiles {
            let url = targetRoot.appending(path: file.relativePath)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AtomicFileWriter.writeInExistingDirectory(file.data, to: url)
        }
        for batch in scan.batches { try writeBatchRecord(batch) }

        var result = MigrationBuildResult()
        var counter = 0
        let ordered = scan.samples.sorted { ($0.uid ?? "") < ($1.uid ?? "") }
        for sample in ordered {
            guard let uid = sample.uid, let decoded = sample.sample else { continue }
            let directory = libraryStore.v2SampleDirectoryURL(targetRoot, sampleUID: uid)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            // A Sample in the Trash takes no new Sources, so it is first written as active and its own bytes follow last.
            let initialRecord = decoded.isTrashed ? try activeVariant(of: sample) : sample.json
            try AtomicFileWriter.writeInExistingDirectory(initialRecord, to: directory.appending(path: "sample.json"))
            result.samples.append(MigratedSampleMapping(
                oldKey: decoded.id, sampleUID: uid, batchID: decoded.batchId,
                oldFolder: "\(sample.batchDirectoryName)/\(sample.directoryName)", trashed: decoded.isTrashed
            ))
            result.sources += try ingest(sample, uid: uid, counter: &counter)
        }
        for sample in ordered where sample.sample?.isTrashed == true {
            guard let uid = sample.uid else { continue }
            try AtomicFileWriter.writeInExistingDirectory(sample.json, to: libraryStore.v2SampleDirectoryURL(targetRoot, sampleUID: uid).appending(path: "sample.json"))
        }
        _ = try libraryStore.syncIndexFromFilesystem(rootURL: targetRoot)
        return result
    }

    private func writeBatchRecord(_ batch: V1Batch) throws {
        guard let decoded = batch.batch, var object = batch.object else { return }
        // Structural remap: V2 derives Batch membership from the Samples, so the V1 member list is dropped.
        object.removeValue(forKey: "sampleKeys")
        let directory = libraryStore.v2BatchDirectoryURL(targetRoot, batchID: decoded.id)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try AtomicFileWriter.writeInExistingDirectory(data, to: directory.appending(path: "batch.json"))
    }

    private func activeVariant(of sample: V1Sample) throws -> Data {
        guard var object = sample.object else { return sample.json }
        object.removeValue(forKey: "deletedAt")
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: Sources

    private func ingest(_ sample: V1Sample, uid: String, counter: inout Int) throws -> [MigratedSourceMapping] {
        var mappings: [MigratedSourceMapping] = []
        for source in sample.sources.sorted(by: { $0.relativePath < $1.relativePath }) {
            try fault(.beforeSource(counter))
            let oldPath = "\(sample.batchDirectoryName)/\(sample.directoryName)/\(source.relativePath)"
            let disposition = dispositions?.dispositionBySHA256[source.sha256]
            let context = Self.context(for: source, disposition: disposition, oldPath: oldPath)
            let adapter = StandardizationAdapterRegistry.adapter(fileName: source.url.lastPathComponent, confirmedWorkflowID: context.workflowID)
            let outcome: AssetIngestResult
            do {
                outcome = try service.ingestAsset(
                    sourceFileURL: source.url, adapter: adapter, targetSampleUID: uid,
                    operationID: Self.operationID(sampleUID: uid, oldPath: oldPath, sha256: source.sha256),
                    context: context, effectiveChannels: Self.channels(of: source), rootURL: targetRoot
                )
            } catch let error as MigrationError {
                throw error
            } catch {
                throw MigrationError.ingestFailed("\(oldPath): \(error.localizedDescription)")
            }
            mappings.append(MigratedSourceMapping(
                oldPath: oldPath, sampleUID: uid, sourceID: outcome.sourceID, sha256: source.sha256, size: source.size,
                fileName: source.url.lastPathComponent, datasetIDs: outcome.datasetIDs, sourceOnlyReason: nil,
                disposition: disposition?.rawValue,
                workflowUnknownReason: Self.isGeneralFolderWithoutWorkflow(relativePath: source.relativePath, workflowID: context.workflowID)
                    ? Self.generalUnknownWorkflowReason : nil
            ))
            try fault(.afterSource(counter))
            counter += 1
        }
        return try withSourceOnlyReasons(mappings, uid: uid)
    }

    /// For every Source that got no Dataset: the recorded reason, so the report never says "stored" without saying why.
    private func withSourceOnlyReasons(_ mappings: [MigratedSourceMapping], uid: String) throws -> [MigratedSourceMapping] {
        guard mappings.contains(where: { $0.datasetIDs.isEmpty }) else { return mappings }
        let summaries = try service.sourceStatusSummaries(forSampleUID: uid, rootURL: targetRoot)
        let reasons: [String: String] = Dictionary(uniqueKeysWithValues: summaries.map { summary in
            switch summary.standardization {
            case let .notStandardized(code, detail): return (summary.sourceID, "\(code): \(detail)")
            case .pending: return (summary.sourceID, "not attempted: no reader for this file type")
            case .standardized: return (summary.sourceID, "")
            }
        })
        return mappings.map { mapping in
            var copy = mapping
            if mapping.datasetIDs.isEmpty { copy.sourceOnlyReason = reasons[mapping.sourceID] ?? "unknown" }
            return copy
        }
    }

    static func operationID(sampleUID: String, oldPath: String, sha256: String) -> String {
        "mig-" + String(AssetHashing.sha256Hex(Data("\(sampleUID)\u{0}\(oldPath)\u{0}\(sha256)".utf8)).prefix(40))
    }

    /// The sidecar becomes the Source's context. The Library folder name is never a source of any value
    /// (it is not even passed in): device and conditions come from the sidecar or the recorded original path.
    static func context(
        for source: V1SourceFile, disposition: ThreeOmegaDispositionList.Disposition?, oldPath: String
    ) -> SourceContextInput {
        var interpretation: [String: String] = ["migration.v1Path": oldPath]
        if let disposition { interpretation[StandardizationDisposition.interpretationKey] = disposition.interpretationValue }
        guard let sidecar = source.sidecar else {
            return SourceContextInput(interpretation: interpretation)
        }
        var conditions: [String: ContextConditionValue] = [:]
        for (key, value) in sidecar.effectiveConditions.sorted(by: { $0.key < $1.key }) where !value.isEmpty {
            conditions[key] = ContextConditionValue(value: value, origin: sidecar.isConditionManuallyOverridden(key) ? .manual : .rule)
        }
        if conditions[BuiltInConditionID.device] == nil, let device = deviceFromOriginalPath(sidecar.sourceFilePath) {
            conditions[BuiltInConditionID.device] = ContextConditionValue(value: device, origin: .fallback)
        }
        let workflow = sidecar.resolvedWorkflow
        let stamp = sidecar.measurementTimestamp
        let origin: ContextOrigin
        switch stamp?.provenance {
        case .instrumentHeader?, .filename?: origin = .rule
        case .filesystemFallback?: origin = .fallback
        default: origin = .unknown
        }
        if let raw = stamp?.rawText { interpretation["measuredAtText"] = raw }
        return SourceContextInput(
            workflowID: workflow.isEmpty ? nil : workflow, workflowOrigin: sidecar.workflowSource == .manual ? .manual : .rule,
            conditions: conditions, measuredAt: stamp?.value.map { ISO8601DateFormatter().string(from: $0) },
            measuredAtOrigin: origin, interpretation: interpretation, legacyPath: sidecar.sourceFilePath
        )
    }

    /// A folder or file name of the *original* path such as `device2`, only when the sidecar has no device condition.
    private static func deviceFromOriginalPath(_ path: String) -> String? {
        for component in path.split(separator: "/").reversed() {
            let name = component.lowercased()
            guard name.hasPrefix("device") else { continue }
            let rest = name.dropFirst("device".count).drop(while: { $0 == "_" || $0 == "-" })
            if !rest.isEmpty, rest.allSatisfy(\.isNumber) { return "device\(rest)" }
        }
        return nil
    }

    static let generalUnknownWorkflowReason = "no workflow recorded in V1; not reclassified by policy"

    static func isGeneralFolderWithoutWorkflow(relativePath: String, workflowID: String?) -> Bool {
        guard workflowID == nil else { return false }
        let parts = relativePath.split(separator: "/")
        return parts.count >= 2 && parts[0].lowercased() == "measurements" && parts[1].lowercased() == "general"
    }

    private static func channels(of source: V1SourceFile) -> [EffectiveChannel]? {
        guard let sidecar = source.sidecar, !sidecar.channels.isEmpty, !WorkflowKey.afm.matches(sidecar.resolvedWorkflow) else { return nil }
        return sidecar.channels.map { EffectiveChannel(id: $0) }
    }
}
