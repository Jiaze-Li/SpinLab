import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import SpinLabApp

/// Tests for the Swift Web Library exporter: measured kind, staleness from `library.sqlite`, raw plots, news, and snapshot export.
@Suite("Web Library Snapshot Exporter")
struct WebLibrarySnapshotExporterTests {
    private static let tinyPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x60, 0x00, 0x00, 0x02,
        0x00, 0x00, 0x01, 0xE2, 0x21, 0xBC, 0x33, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-web-export-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeJSON(_ object: Any, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url)
    }

    private func makeV2Library(in root: URL) throws {
        try writeJSON(["version": 2], to: root.appending(path: "_spinlab/layout_version.json"))
        try FileManager.default.createDirectory(at: root.appending(path: "index"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "records/batches"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "records/samples"), withIntermediateDirectories: true)
    }

    private func makeRulesBook(in dir: URL) throws {
        try writeJSON([
            "registry": [
                "labOptions": ["LabA"],
                "growthMaterialOptions": ["SRO"],
            ],
        ], to: dir.appending(path: "library_import_rules.json"))
        try writeJSON([
            "sampleId": [
                "matches": [["type": "starts-with", "value": "PN"]],
            ],
            "substrate": [
                "treatments": [["displayName": "o", "matches": [] as [Any]]],
                "materials": [["displayName": "STO"]],
                "orientations": [["displayName": "(110)"]],
            ],
        ], to: dir.appending(path: "sample_identification.json"))
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Measured kind

    @Test("sweep axis names the test even when method is missing or mismatched")
    func measuredKindBySweep() {
        #expect(WebLibraryMeasuredKind.measuredKind(method: "RT", xQuantity: "temperature", fileName: "a.dat", signal: "Bridge 1") == "RT")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "unknown", xQuantity: "temperature", fileName: "a.dat", signal: "Bridge 1") == "RT")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "MR", xQuantity: "temperature", fileName: "a.dat", signal: "Bridge 1") == "RT")
        #expect(WebLibraryMeasuredKind.measuredKind(method: nil, xQuantity: "angle", fileName: "a.dat", signal: "Bridge 1") == "rotation")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "IV", xQuantity: "current", fileName: "a.dat", signal: "Bridge 1") == "IV")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "unknown", xQuantity: "position", fileName: "a.dat", signal: "Bridge 1") == "AFM")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "rsm", xQuantity: "reciprocal", fileName: "a.dat", signal: "Bridge 1") == "RSM")
    }

    @Test("field sweeps distinguish AHE, MR, channel geometry, and ambiguous labels")
    func measuredKindFieldSweeps() {
        #expect(WebLibraryMeasuredKind.measuredKind(method: "ahe", xQuantity: "field", fileName: "a.dat", signal: "Bridge 1") == "AHE")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "3w", xQuantity: "field", fileName: "a.dat", signal: "Bridge 1") == "AHE")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "2w", xQuantity: "field", fileName: "a.dat", signal: "Bridge 1") == "AHE")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "MR", xQuantity: "field", fileName: "a.dat", signal: "Bridge 1") == "MR")

        let multi = "S1_ch2_Rxx_ch3_Rxy_5K.dat"
        #expect(WebLibraryMeasuredKind.measuredKind(method: "unknown", xQuantity: "field", fileName: multi, signal: "Bridge 2") == "MR")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "unknown", xQuantity: "field", fileName: multi, signal: "Bridge 3") == "AHE")
        #expect(WebLibraryMeasuredKind.measuredKind(method: "unknown", xQuantity: "field", fileName: multi, signal: "Bridge 1") == nil)
        #expect(WebLibraryMeasuredKind.measuredKind(method: "unknown", xQuantity: "field", fileName: "ch1_S1_ch2_S2_Rxy.dat", signal: "Bridge 1") == "AHE")

        // Ambiguous or unknown
        #expect(WebLibraryMeasuredKind.measuredKind(method: "unknown", xQuantity: "field", fileName: "a.dat", signal: "Bridge 1") == nil)
        #expect(WebLibraryMeasuredKind.measuredKind(method: "MR", xQuantity: "field", fileName: "S1_ch1_Rxy.dat", signal: "Bridge 1") == nil)
        #expect(WebLibraryMeasuredKind.measuredKind(method: "XY", xQuantity: "field", fileName: "a.dat", signal: "Bridge 1") == nil)
        #expect(WebLibraryMeasuredKind.measuredKind(method: "unknown", xQuantity: "frequency", fileName: "a.dat", signal: "Bridge 1") == nil)
        #expect(WebLibraryMeasuredKind.measuredKind(method: "unknown", xQuantity: nil, fileName: "a.dat", signal: "Bridge 1") == nil)
    }

    @Test("rotation plane and filename temperature parsing")
    func rotationPlaneAndTemperature() {
        #expect(WebLibraryMeasuredKind.rotationPlane(method: "XY", fileName: "a.dat") == "XY")
        #expect(WebLibraryMeasuredKind.rotationPlane(method: "rot", fileName: "S1_yz_50K.dat") == "YZ")
        #expect(WebLibraryMeasuredKind.rotationPlane(method: "rot", fileName: "S1_10K.dat") == nil)

        #expect(WebLibraryMeasuredKind.temperatureFromFilename("S1_T_50.003K_3w.lvm") == 50.003)
        #expect(WebLibraryMeasuredKind.temperatureFromFilename("S1_300K_MR.dat") == 300.0)
        #expect(WebLibraryMeasuredKind.temperatureFromFilename("S1_13Hz_1kHz.dat") == nil)
    }

    // MARK: - Result staleness from _spinlab/library.sqlite

    @Test("result staleness reads _spinlab/library.sqlite and flags stale and missing datasets")
    func resultStalenessFromLibrarySQLite() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        try makeV2Library(in: tmp)

        let dbURL = tmp.appending(path: "_spinlab/library.sqlite")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        let create = "CREATE TABLE assets (asset_id TEXT PRIMARY KEY, kind TEXT, current_revision INTEGER, status TEXT);"
        #expect(sqlite3_exec(db, create, nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "INSERT INTO assets VALUES ('dst_current', 'dataset', 1, 'ready');", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "INSERT INTO assets VALUES ('dst_revised', 'dataset', 3, 'ready');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        try writeJSON([
            "id": "PN100 - STO",
            "sampleUID": "smp_a",
            "batchId": "PN100",
            "displayName": "PN100 - STO",
            "results": [
                "r_fresh": [
                    "value": 1.0,
                    "method": ["extraction": "HFE", "algorithm": 1] as [String: Any],
                    "sources": [["sampleUID": "smp_a", "datasetID": "dst_current", "revision": 1]],
                    "confirmations": ["ok"],
                ],
                "r_stale_rev": [
                    "value": 2.0,
                    "method": ["extraction": "WA", "algorithm": 1] as [String: Any],
                    "sources": [["sampleUID": "smp_a", "datasetID": "dst_revised", "revision": 1]],
                    "confirmations": ["confirmed by Jack"],
                ],
                "r_stale_missing": [
                    "value": 3.0,
                    "method": ["extraction": "WA", "algorithm": 1] as [String: Any],
                    "sources": [["sampleUID": "smp_a", "datasetID": "dst_deleted", "revision": 1]],
                ],
                "r_unverified": [
                    "value": 4.0,
                    "method": ["extraction": "HFE"],
                ],
                "r_hand": [
                    "value": 5.0,
                    "method": ["handEntered": true],
                ],
            ] as [String: Any],
        ], to: tmp.appending(path: "records/samples/smp_a/sample.json"))

        let disk = try WebLibrarySnapshotExporter.loadDiskSampleResults(libraryRoot: tmp)
        let results = try #require(disk["smp_a"]?["results"] as? [String: [String: Any]])

        #expect(results["r_fresh"]?["staleness"] == nil)
        let staleRev = try #require(results["r_stale_rev"]?["staleness"] as? [String: Any])
        #expect(staleRev["status"] as? String == "stale")
        #expect((staleRev["reasons"] as? [String])?.contains { $0.contains("r1 -> r3") } == true)

        let staleMissing = try #require(results["r_stale_missing"]?["staleness"] as? [String: Any])
        #expect(staleMissing["status"] as? String == "stale")
        #expect((staleMissing["reasons"] as? [String])?.contains { $0.contains("no longer available") } == true)

        let unverified = try #require(results["r_unverified"]?["staleness"] as? [String: Any])
        #expect(unverified["status"] as? String == "unverified")
        #expect(results["r_hand"]?["staleness"] == nil)
    }

    // MARK: - Full export & News safety

    @Test("news thumbnail safety contract accepts valid paths and rejects traversal or absolute paths")
    func newsThumbnailSafety() {
        let validSHA = String(repeating: "a", count: 64)
        #expect(WebLibraryNewsExporter.isSafeNewsThumbnailSrc("./raw-plots/images/aa/\(validSHA).png") == true)
        #expect(WebLibraryNewsExporter.isSafeNewsThumbnailSrc("./research/topic-1/fig.png") == true)
        #expect(WebLibraryNewsExporter.isSafeNewsThumbnailSrc("./raw-plots/images/bb/\(validSHA).png") == false)
        #expect(WebLibraryNewsExporter.isSafeNewsThumbnailSrc("./raw-plots/../secret.png") == false)
        #expect(WebLibraryNewsExporter.isSafeNewsThumbnailSrc("/Users/jack/plot.png") == false)
        #expect(WebLibraryNewsExporter.isSafeNewsThumbnailSrc("./raw-plots/images/aa/\(validSHA).png?v=1") == false)
    }

    @Test("corrupt or duplicate result catalog fails closed")
    func resultCatalogFailClosed() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        try makeV2Library(in: tmp)
        let catURL = tmp.appending(path: "_spinlab/result_definitions.json")
        try Data("{corrupt".utf8).write(to: catURL)
        #expect(throws: Error.self) { try WebLibrarySnapshotExporter.loadResultCatalog(libraryRoot: tmp) }

        try writeJSON([
            "version": 1,
            "definitions": [
                ["definitionID": "rdef_dup", "name": "A", "unit": "Ohm", "qualifier": ""],
                ["definitionID": "rdef_dup", "name": "B", "unit": "Oe", "qualifier": ""],
            ],
        ], to: catURL)
        #expect(throws: Error.self) { try WebLibrarySnapshotExporter.loadResultCatalog(libraryRoot: tmp) }
    }

    @Test("full snapshot export writes library, news, new sample form, report, raw plots, and curves")
    func fullSnapshotExport() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let lib = tmp.appending(path: "lib")
        let out = tmp.appending(path: "out")
        let rules = tmp.appending(path: "rules")
        try makeV2Library(in: lib)
        try makeRulesBook(in: rules)

        try writeJSON([
            "id": "PN100 - STO",
            "sampleUID": "smp_a",
            "batchId": "PN100",
            "displayName": "PN100 - STO",
            "results": ["r1": ["value": 1.5, "method": ["handEntered": true]]],
        ], to: lib.appending(path: "records/samples/smp_a/sample.json"))
        try writeJSON([
            "version": 2,
            "createdAt": "2026-01-01T00:00:00Z",
            "updatedAt": "2026-12-26T15:00:00Z",
            "metadataColumnOrder": [] as [Any],
            "batches": [["id": "PN100", "displayName": "PN100", "sampleKeys": ["PN100 - STO"]]],
            "samples": [[
                "id": "PN100 - STO",
                "sampleUID": "smp_a",
                "batchId": "PN100",
                "displayName": "PN100 - STO",
            ]],
        ], to: lib.appending(path: "index/library_index.json"))

        let picData = Self.tinyPNG + Data("smp_a:src_1:0".utf8)
        let picSHA = sha256(picData)
        let picURL = lib.appending(path: "_spinlab/raw_plots/images/smp_a/src_1/0.png")
        try FileManager.default.createDirectory(at: picURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try picData.write(to: picURL)
        try writeJSON([
            "schema": "spinlab.raw-plots/v1",
            "sourceID": "src_1",
            "sampleUID": "smp_a",
            "fileName": "src_1.lvm",
            "method": "3w",
            "device": "0deg",
            "measuredAt": "2026-12-26T14:20:00Z",
            "plots": [[
                "id": "0",
                "image": "0.png",
                "sha256": picSHA,
                "signal": "3w X",
                "component": "x",
                "harmonic": 3,
                "temperatureK": 30.0,
                "xQuantity": "field",
                "segment": 1,
                "segments": 1,
                "review": [] as [Any],
            ]],
            "notDrawn": [] as [Any],
        ], to: lib.appending(path: "_spinlab/raw_plots/index/smp_a/src_1.json"))

        let result = try WebLibrarySnapshotExporter.export(
            libraryRoot: lib,
            outputDir: out,
            rulesBookDir: rules,
            exportedAt: "2026-12-27T00:00:00Z",
            log: { _ in }
        )
        #expect(result.fatal == false)

        let fm = FileManager.default
        #expect(fm.fileExists(atPath: out.appending(path: "data/library.json").path))
        #expect(fm.fileExists(atPath: out.appending(path: "data/news.json").path))
        #expect(fm.fileExists(atPath: out.appending(path: "data/new_sample_form.json").path))
        #expect(fm.fileExists(atPath: out.appending(path: "data/export_report.json").path))
        #expect(fm.fileExists(atPath: out.appending(path: "raw-plots/samples/smp_a.json").path))
        #expect(fm.fileExists(atPath: out.appending(path: "raw-plots/overview.json").path))
        #expect(fm.fileExists(atPath: out.appending(path: "raw-plots/images/\(picSHA.prefix(2))/\(picSHA).png").path))

        let newsData = try Data(contentsOf: out.appending(path: "data/news.json"))
        let newsObj = try #require(try JSONSerialization.jsonObject(with: newsData) as? [String: Any])
        #expect(newsObj["schema"] as? String == "spinlab.news/v1")
        let items = try #require(newsObj["items"] as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items[0]["id"] as? String == "newdata/smp_a/2026-12-26")
    }

    @Test("v2 chart assets are resolved from _spinlab/library.sqlite and damaged images warn")
    func chartAssetsFromLibrarySQLite() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        try makeV2Library(in: tmp)

        let plotDir = tmp.appending(path: "storage/plots/plt_1")
        try FileManager.default.createDirectory(at: plotDir, withIntermediateDirectories: true)
        let goodBytes = Self.tinyPNG + Data("good-plot".utf8)
        let goodSHA = sha256(goodBytes)
        try goodBytes.write(to: plotDir.appending(path: "plot.png"))
        try writeJSON(["resolvedTitle": "Sample 3w Plot"], to: plotDir.appending(path: "manifest.json"))

        let dbURL = tmp.appending(path: "_spinlab/library.sqlite")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        let schema = """
        CREATE TABLE assets (asset_id TEXT PRIMARY KEY, kind TEXT, status TEXT, storage_rel_path TEXT, files_json TEXT, created_at TEXT, current_revision INTEGER DEFAULT 1);
        CREATE TABLE asset_dependencies (consumer_asset_id TEXT, upstream_asset_id TEXT, dependency_kind TEXT);
        CREATE TABLE sample_asset_links (asset_id TEXT, sample_uid TEXT, ownership_status TEXT);
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
        let filesJSON = "[{\"name\":\"plot.png\",\"sha256\":\"\(goodSHA)\"}]"
        #expect(sqlite3_exec(db, "INSERT INTO assets VALUES ('plt_1', 'plot', 'ready', 'storage/plots/plt_1', '\(filesJSON)', '2026-12-26T00:00:00Z', 1);", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "INSERT INTO asset_dependencies VALUES ('plt_1', 'dst_1', 'live_input');", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "INSERT INTO asset_dependencies VALUES ('dst_1', 'src_1', 'dataset_source');", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "INSERT INTO sample_asset_links VALUES ('src_1', 'smp_a', 'active');", nil, nil, nil) == SQLITE_OK)

        // Second plot with mismatched sha256 should warn and not export.
        let badDir = tmp.appending(path: "storage/plots/plt_bad")
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        try Data("tampered".utf8).write(to: badDir.appending(path: "plot.png"))
        let badFilesJSON = "[{\"name\":\"plot.png\",\"sha256\":\"\(String(repeating: "0", count: 64))\"}]"
        #expect(sqlite3_exec(db, "INSERT INTO assets VALUES ('plt_bad', 'plot', 'ready', 'storage/plots/plt_bad', '\(badFilesJSON)', '2026-12-26T00:00:01Z', 1);", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "INSERT INTO asset_dependencies VALUES ('plt_bad', 'dst_1', 'live_input');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        let (sources, warnings) = WebLibraryChartAssets.collectActiveChartSources(
            libraryRoot: tmp,
            uidToKey: ["smp_a": "PN100 - STO"]
        )
        #expect(sources.count == 1)
        #expect(sources[0].sourceFile == "Sample 3w Plot.png")
        #expect(warnings.contains { ($0["code"] as? String) == "damaged_active_chart_image" })
    }

    @Test("new sample form normalizes default substrate treatment and rejects missing options")
    func newSampleFormValidationAndDefaultTreatment() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let rules = tmp.appending(path: "rules")
        try writeJSON([
            "registry": [
                "labOptions": ["LabA"],
                "growthMaterialOptions": ["SRO"],
            ],
        ], to: rules.appending(path: "library_import_rules.json"))
        try writeJSON([
            "sampleId": ["matches": [["type": "starts-with", "value": "PN"]]],
            "substrate": [
                "treatments": [
                    ["displayName": "A", "matches": [["value": "annealed"]]],
                    ["displayName": "As-received", "matches": [["value": "(o)"]]],
                ],
                "materials": [["displayName": "STO"]],
                "orientations": [["displayName": "(001)"]],
            ],
        ], to: rules.appending(path: "sample_identification.json"))

        let form = try WebLibraryNewSampleFormExporter.build(rulesBookDir: rules)
        let substrate = try #require(form["substrate"] as? [String: Any])
        #expect(substrate["defaultTreatment"] as? String == "As-received")

        // Empty lab options must fail closed.
        let badRules = tmp.appending(path: "bad_rules")
        try writeJSON(["registry": ["labOptions": [] as [Any], "growthMaterialOptions": ["SRO"]]], to: badRules.appending(path: "library_import_rules.json"))
        try writeJSON(["sampleId": ["matches": [] as [Any]], "substrate": ["treatments": [] as [Any], "materials": [["displayName": "STO"]], "orientations": [["displayName": "(001)"]]]], to: badRules.appending(path: "sample_identification.json"))
        #expect(throws: Error.self) { try WebLibraryNewSampleFormExporter.build(rulesBookDir: badRules) }
    }

    @Test("growth projection merges into library.json and new_sample_form.json using English tag labels")
    func growthProjectionMerge() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let lib = tmp.appending(path: "lib")
        let out = tmp.appending(path: "out")
        let rules = tmp.appending(path: "rules")
        try makeV2Library(in: lib)
        try makeRulesBook(in: rules)

        try writeJSON([
            "id": "PN100 - STO",
            "sampleUID": "smp_a",
            "batchId": "PN100",
            "displayName": "PN100 - STO",
            "numericTags": ["温度": 700.0],
        ], to: lib.appending(path: "records/samples/smp_a/sample.json"))
        try writeJSON([
            "version": 2,
            "createdAt": "2026-01-01T00:00:00Z",
            "updatedAt": "2026-12-26T15:00:00Z",
            "metadataColumnOrder": [] as [Any],
            "batches": [["id": "PN100", "displayName": "PN100", "sampleKeys": ["PN100 - STO"]]],
            "samples": [["id": "PN100 - STO", "sampleUID": "smp_a", "batchId": "PN100", "displayName": "PN100 - STO", "numericTags": ["温度": 700.0]]],
        ], to: lib.appending(path: "index/library_index.json"))
        try writeJSON([
            "schemaVersion": 1,
            "rulesVersion": "r1",
            "tags": [["id": "temp", "label": "Temperature", "kind": "number", "unit": "C"]],
            "forms": [["growthType": "PLD", "label": "PLD", "rulesVersion": "r1", "fields": [] as [Any]]],
            "batches": [["batchId": "PN100", "tailGrowthId": "g1"]],
            "growths": [[
                "id": "g1",
                "batchId": "PN100",
                "order": 0,
                "typeId": "PLD",
                "typeLabel": "PLD",
                "participants": [["uid": "smp_a", "state": "live"]],
                "parameters": [["tag": "temp", "label": "Temperature", "unit": "C", "kind": "number", "value": 700.0, "display": "700 C"]],
                "pending": [] as [Any],
                "fingerprint": "fp1",
                "operationIds": ["op1"],
            ]],
        ], to: lib.appending(path: "index/growth_projection.json"))

        let result = try WebLibrarySnapshotExporter.export(libraryRoot: lib, outputDir: out, rulesBookDir: rules, exportedAt: "2026-12-27T00:00:00Z", log: { _ in })
        #expect(result.fatal == false)

        let libObj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: out.appending(path: "data/library.json"))) as? [String: Any])
        let filters = try #require(libObj["filters"] as? [String: Any])
        #expect(filters["numericTagNames"] as? [String] == ["Temperature"])
        #expect(libObj["growth"] != nil)

        let formObj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: out.appending(path: "data/new_sample_form.json"))) as? [String: Any])
        #expect(formObj["growthContract"] as? Int == 2)
        #expect((formObj["growthForms"] as? [Any])?.count == 1)
    }
}
