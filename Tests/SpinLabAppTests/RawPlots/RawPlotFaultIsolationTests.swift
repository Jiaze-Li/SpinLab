import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Stage 6 (PR 6A): fault isolation for RawPlotStore, RawPlotRun slug disambiguation,
/// and multi-Dataset Sources.
@Suite("Raw plot fault isolation", .isolatedWriteLease)
struct RawPlotFaultIsolationTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-rawplot-fault-\(UUID().uuidString)", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func validRecord(sampleUID: String, sourceID: String) -> RawPlotRecord {
        RawPlotRecord(
            sourceID: sourceID,
            sampleUID: sampleUID,
            sampleName: "S1",
            fileName: "\(sourceID).lvm",
            workflowID: "3omega",
            method: "AHE",
            device: nil,
            temperatureK: 300,
            measuredAt: nil,
            measuredAtOrigin: nil,
            inputs: [],
            fingerprint: "fp-\(sourceID)",
            plots: [],
            notDrawn: []
        )
    }

    @Test("RawPlotStore.records() skips corrupt JSON, bad schema, and identity mismatches while returning valid siblings")
    func storeRecordsIsolatesBadFilesAndMismatches() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let indexRoot = root.appending(path: "_spinlab/raw_plots/index", directoryHint: .isDirectory)
        let sampleA = indexRoot.appending(path: "smp_a", directoryHint: .isDirectory)
        let sampleB = indexRoot.appending(path: "smp_b", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sampleA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sampleB, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        // Valid record
        try encoder.encode(validRecord(sampleUID: "smp_a", sourceID: "src_ok"))
            .write(to: sampleA.appending(path: "src_ok.json"))
        // Corrupt JSON
        try Data("{not json".utf8)
            .write(to: sampleA.appending(path: "src_corrupt.json"))
        // Wrong sampleUID
        try encoder.encode(validRecord(sampleUID: "smp_other", sourceID: "src_wrong_uid"))
            .write(to: sampleA.appending(path: "src_wrong_uid.json"))
        // Wrong sourceID
        try encoder.encode(validRecord(sampleUID: "smp_a", sourceID: "src_other"))
            .write(to: sampleA.appending(path: "src_wrong_src.json"))
        // Unexpected schema
        var badSchema = validRecord(sampleUID: "smp_b", sourceID: "src_bad_schema")
        badSchema.schema = "spinlab.raw-plots/v999"
        try encoder.encode(badSchema)
            .write(to: sampleB.appending(path: "src_bad_schema.json"))
        // Valid sibling in second sample
        try encoder.encode(validRecord(sampleUID: "smp_b", sourceID: "src_ok_b"))
            .write(to: sampleB.appending(path: "src_ok_b.json"))
        // Stray regular file in index root (must not fail listing)
        try Data("stray".utf8)
            .write(to: indexRoot.appending(path: "README.txt"))

        let store = RawPlotStore(rootURL: root)
        let loaded = try store.records()
        let ids = Set(loaded.map { "\($0.sampleUID)/\($0.sourceID)" })
        #expect(ids == ["smp_a/src_ok", "smp_b/src_ok_b"])
    }

    @Test("RawPlotRun disambiguates colliding signal slugs so both images are saved with unique IDs")
    func slugCollisionDisambiguated() throws {
        let s = try AssetTestSupport.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        LibraryWriteLease.shared.acquire(rootURL: s.root)
        defer { LibraryWriteLease.shared.release() }

        let file = try AssetTestSupport.writeFixture(seed: 1, name: "collide.ibw")
        let ingested = try AssetTestSupport.ingest(s, file: file, target: s.uidA)
        let datasetID = try #require(ingested.datasetIDs.first)

        // Mutate the stored AFM dataset so two channels normalize to the same slug ("v-x").
        let loaded = try s.service.loadDataset(datasetID: datasetID, codec: AFMDatasetCodec(), rootURL: s.root)
        var channels = loaded.dataset.channels
        #expect(channels.count >= 2)
        channels[0] = CanonicalAFMChannel(
            id: channels[0].id,
            sourceIndex: channels[0].sourceIndex,
            sourceLabel: channels[0].sourceLabel,
            semanticTypeRaw: channels[0].semanticTypeRaw,
            displayLabel: "V_x",
            values: channels[0].values,
            canonicalUnit: channels[0].canonicalUnit,
            sourceUnit: channels[0].sourceUnit,
            provenance: channels[0].provenance
        )
        channels[1] = CanonicalAFMChannel(
            id: channels[1].id,
            sourceIndex: channels[1].sourceIndex,
            sourceLabel: channels[1].sourceLabel,
            semanticTypeRaw: channels[1].semanticTypeRaw,
            displayLabel: "V+x",
            values: channels[1].values,
            canonicalUnit: channels[1].canonicalUnit,
            sourceUnit: channels[1].sourceUnit,
            provenance: channels[1].provenance
        )
        let updated = CanonicalAFMDataset(
            sourceRef: loaded.dataset.sourceRef,
            title: loaded.dataset.title,
            xCoordinates: loaded.dataset.xCoordinates,
            yCoordinates: loaded.dataset.yCoordinates,
            channels: channels,
            sourceMetadata: loaded.dataset.sourceMetadata
        )
        let payload = try AFMDatasetCodec().encode(updated)
        let revDir = s.root.appending(path: "storage/\(datasetID)/rev_1", directoryHint: .isDirectory)
        var fileRecords: [[String: Any]] = []
        for file in payload.files {
            try file.data.write(to: revDir.appending(path: file.name), options: .atomic)
            fileRecords.append([
                "name": file.name,
                "sha256": AssetHashing.sha256Hex(file.data),
                "size": file.data.count
            ])
        }
        let filesJSON = String(decoding: try JSONSerialization.data(withJSONObject: fileRecords), as: UTF8.self)
        let db = try #require(try LibraryAssetDatabase.open(rootURL: s.root, createIfMissing: false, fileManager: .default))
        try db.execute("UPDATE assets SET files_json = ? WHERE asset_id = ?;", [.text(filesJSON), .text(datasetID)])

        let report = try RawPlotCommand.draw(.init(), libraryRoot: s.root, lease: .shared)
        #expect(report.state == "done" && report.failed.isEmpty)

        let record = try #require(try RawPlotStore(rootURL: s.root).record(sampleUID: s.uidA, sourceID: ingested.sourceID))
        let plotIDs = record.plots.map(\.id)
        let imageNames = record.plots.map(\.image)
        #expect(Set(plotIDs).count == plotIDs.count)
        #expect(Set(imageNames).count == imageNames.count)
        #expect(plotIDs.contains("1-1-v-x"))
        #expect(plotIDs.contains("1-1-v-x-2"))
        #expect(try RawPlotStore(rootURL: s.root).hasAllFiles(record))
    }

    @Test("Multi-Dataset Source isolates a corrupt Dataset so its valid sibling still draws")
    func multiDatasetFaultIsolation() throws {
        let s = try AssetTestSupport.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        LibraryWriteLease.shared.acquire(rootURL: s.root)
        defer { LibraryWriteLease.shared.release() }

        let file = try AssetTestSupport.writeFixture(seed: 2, name: "multi.ibw")
        let ingested = try AssetTestSupport.ingest(s, file: file, target: s.uidA)
        let goodDatasetID = try #require(ingested.datasetIDs.first)

        // Clone goodDatasetID as a second ready Dataset linked to the same Source, then corrupt its matrix.
        let badDatasetID = "dst_corrupt_sibling"
        let db = try #require(try LibraryAssetDatabase.open(rootURL: s.root, createIfMissing: false, fileManager: .default))
        try db.execute(
            """
            INSERT INTO assets (asset_id, kind, format, status, storage_rel_path, current_revision, sha256, byte_size, original_filename, live_state, error_message, files_json, created_at, updated_at)
            SELECT ?, kind, format, status, ?, current_revision, sha256, byte_size, original_filename, live_state, error_message, files_json, created_at, updated_at
            FROM assets WHERE asset_id = ?;
            """,
            [.text(badDatasetID), .text("storage/\(badDatasetID)/rev_1"), .text(goodDatasetID)]
        )
        try db.execute(
            """
            INSERT INTO asset_dependencies (consumer_asset_id, upstream_asset_id, dependency_kind, signal_locator)
            SELECT ?, upstream_asset_id, dependency_kind, signal_locator
            FROM asset_dependencies WHERE consumer_asset_id = ? AND dependency_kind = 'dataset_source';
            """,
            [.text(badDatasetID), .text(goodDatasetID)]
        )
        let badRevDir = s.root.appending(path: "storage/\(badDatasetID)/rev_1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: badRevDir, withIntermediateDirectories: true)
        try Data("not a valid matrix".utf8).write(to: badRevDir.appending(path: AFMDatasetCodec.matricesName))

        let report = try RawPlotCommand.draw(.init(), libraryRoot: s.root, lease: .shared)
        #expect(report.state == "partial")
        #expect(report.failed.count == 1)
        #expect(report.failed[0].sourceID == ingested.sourceID)
        #expect(report.failed[0].reasons.contains { $0.contains(badDatasetID) })
        let store = RawPlotStore(rootURL: s.root)
        let record = try #require(try store.record(sampleUID: s.uidA, sourceID: ingested.sourceID))
        #expect(!record.plots.isEmpty)
        #expect(record.plots.allSatisfy { $0.datasetID == goodDatasetID })
        #expect(record.notDrawn.contains { $0.contains(badDatasetID) })
        #expect(record.failedDatasets?.contains { $0.contains(badDatasetID) } == true)
        #expect(!store.hasRecord(sampleUID: s.uidA, sourceID: ingested.sourceID))

        // Second run while corrupt: must NOT be cached as unchanged complete success.
        let second = try RawPlotCommand.draw(.init(), libraryRoot: s.root, lease: .shared)
        #expect(second.state == "partial")
        #expect(second.unchanged == 0)
        #expect(second.drawn == 1)
        #expect(second.failed.count == 1)

        // Repair the corrupt Dataset revision directory and verify the third run recovers to done.
        let goodRevDir = s.root.appending(path: "storage/\(goodDatasetID)/rev_1", directoryHint: .isDirectory)
        try FileManager.default.removeItem(at: badRevDir)
        try FileManager.default.copyItem(at: goodRevDir, to: badRevDir)
        let recovered = try RawPlotCommand.draw(.init(), libraryRoot: s.root, lease: .shared)
        #expect(recovered.state == "done" && recovered.failed.isEmpty)
        let repaired = try #require(try store.record(sampleUID: s.uidA, sourceID: ingested.sourceID))
        #expect(repaired.failedDatasets == nil)
        #expect(repaired.plots.contains { $0.datasetID == goodDatasetID })
        #expect(repaired.plots.contains { $0.datasetID == badDatasetID })
        #expect(store.hasRecord(sampleUID: s.uidA, sourceID: ingested.sourceID))
    }
}
