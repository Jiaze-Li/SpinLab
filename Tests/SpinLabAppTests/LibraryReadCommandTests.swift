// Tests for Stage 1 of #1012: read-only `library query`, `library export-table`, and `library raw-file` commands on synthetic Libraries.
import Foundation
import SpinLabCore
import SpinLabDomain
import Testing
@testable import SpinLabApp

@Suite("Library read-only commands (#1012)", .rulesGlobalState)
struct LibraryReadCommandTests {
    private struct World {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "SpinLab_LibRead_\(UUID().uuidString)", directoryHint: .isDirectory)
        var library: URL { base.appending(path: "lib", directoryHint: .isDirectory) }
        var outDir: URL { base.appending(path: "out", directoryHint: .isDirectory) }
        var srcDir: URL { base.appending(path: "src", directoryHint: .isDirectory) }
        let store = LibraryStore()
        let service: LibraryAssetService
        let sampleA: LibrarySample
        let sampleB: LibrarySample
        let sampleEmpty: LibrarySample
        var environment = InboxAgentCommandLine.Environment()

        var uidA: String { sampleA.sampleUID ?? sampleA.id }
        var uidB: String { sampleB.sampleUID ?? sampleB.id }
        var uidEmpty: String { sampleEmpty.sampleUID ?? sampleEmpty.id }

        init() throws {
            let fm = FileManager.default
            let lib = base.appending(path: "lib", directoryHint: .isDirectory)
            let out = base.appending(path: "out", directoryHint: .isDirectory)
            let src = base.appending(path: "src", directoryHint: .isDirectory)
            for dir in [lib, out, src] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try store.initializeV2Library(at: lib)
            service = LibraryAssetService(libraryStore: store)
            sampleA = try AssetTestSupport.makeSample(store: store, root: lib, batch: "ZZ10")
            sampleB = try AssetTestSupport.makeSample(store: store, root: lib, batch: "ZZ20")
            sampleEmpty = try AssetTestSupport.makeSample(store: store, root: lib, batch: "ZZ30")

            environment.configureRules = { "test" }
            environment.isolation = nil
            environment.settingsStore = LibrarySettingsStore(
                settingsURL: base.appending(path: "library_settings.json"), isolation: nil
            )
            environment.lease = LibraryWriteLease(
                lockDirectory: base.appending(path: "locks", directoryHint: .isDirectory)
            )
            var settings = environment.settingsStore.load()
            settings.rootPath = lib.path
            try environment.settingsStore.save(settings)
        }

        func writeSourceFile(name: String, data: Data) throws -> URL {
            let url = srcDir.appending(path: "\(UUID().uuidString)_\(name)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let fileURL = url.appending(path: name)
            try data.write(to: fileURL)
            return fileURL
        }

        func ingest(
            name: String,
            data: Data,
            sampleUID: String,
            workflowID: String? = nil,
            workflowOrigin: ContextOrigin = .unknown,
            conditions: [String: ContextConditionValue] = [:],
            measuredAt: String? = nil,
            measuredAtOrigin: ContextOrigin = .unknown,
            channels: [EffectiveChannel]? = nil
        ) throws -> SourceReceipt {
            let fileURL = try writeSourceFile(name: name, data: data)
            let context = SourceContextInput(
                workflowID: workflowID,
                workflowOrigin: workflowOrigin,
                conditions: conditions,
                measuredAt: measuredAt,
                measuredAtOrigin: measuredAtOrigin
            )
            return try service.ingestSource(
                SourceIngestRequest(
                    sourceFileURL: fileURL,
                    targetSampleUID: sampleUID,
                    operationID: "op-\(UUID().uuidString)",
                    context: context,
                    effectiveChannels: channels
                ),
                rootURL: library
            )
        }

        func run(_ args: [String]) throws -> (output: String?, exitCode: Int32) {
            try InboxAgentCommandLine.run(
                command: "library",
                arguments: ["SpinLab", "--inbox-agent", "library"] + args,
                environment: environment
            )
        }

        func remove() { try? FileManager.default.removeItem(at: base) }
    }

    private struct StaticTableAdapter: AssetStandardizationAdapter {
        let adapterID: String
        let content: StandardizedDatasetContent
        func standardize(sourceBytes: Data, originalFileName: String) throws -> [StandardizedDatasetItem] {
            [StandardizedDatasetItem(content: content, signalLocators: [])]
        }
    }

    private static func mappedDatasetContent() throws -> StandardizedDatasetContent {
        let cols: [SemanticDatasetColumn] = [
            SemanticDatasetColumn(
                stableSourceKey: "col_0",
                sourceColumnIndex: 0,
                rawLabel: "Magnetic Field (Oe)",
                instrumentChannelLabel: nil,
                values: [0.0, 0.5, 1.0],
                valueUnit: .magneticField(.tesla),
                sourceUnit: .magneticField(.oersted),
                semantics: MeasurementColumnSemantics(
                    quantity: .externalMagneticField,
                    role: .sweepAxis,
                    harmonic: .unspecified,
                    component: nil,
                    amplitudeBasis: nil,
                    valueOrigin: .setpoint,
                    channelSlot: measurementFileChannelID
                )
            ),
            SemanticDatasetColumn(
                stableSourceKey: "col_1",
                sourceColumnIndex: 1,
                rawLabel: "Vxy_3w_X (V)",
                instrumentChannelLabel: "CH1",
                values: [1.25e-6, -2.5e-6, 3.75e-6],
                valueUnit: .voltage(.volt),
                sourceUnit: .voltage(.microvolt),
                semantics: MeasurementColumnSemantics(
                    quantity: .voltage,
                    role: .transverse,
                    harmonic: .order(3),
                    component: .x,
                    amplitudeBasis: .rms,
                    valueOrigin: .measured,
                    channelSlot: "ch1"
                )
            ),
            SemanticDatasetColumn(
                stableSourceKey: "col_2",
                sourceColumnIndex: 2,
                rawLabel: "Aux_Flag",
                instrumentChannelLabel: nil,
                values: [0.0, 1.0, 2.0],
                valueUnit: .raw("counts"),
                sourceUnit: .raw("counts"),
                semantics: nil
            ),
        ]
        let dataset = StandardizedTableDataset(
            loaderFormat: .ppmsDAT,
            rowCount: 3,
            columns: cols,
            diagnostics: [MeasurementDiagnostic(code: "test_diag", message: "synthetic diagnostic")],
            rawMetadata: MeasurementRawMetadata(declaredColumnNames: ["Magnetic Field (Oe)", "Vxy_3w_X (V)", "Aux_Flag"]),
            mappingProvenance: MappingProvenanceSnapshot(
                profileID: "prof_synth",
                profileVersion: 1,
                profileContentHash: "abc123",
                profileSnapshotJSON: "{}",
                contextDigest: "ctx123",
                appliedAt: "2026-01-01T00:00:00Z"
            ),
            effectiveContext: EffectiveContextSnapshot(
                workflowID: "3w",
                conditions: ["temperature": ContextConditionValue(value: "70 K", origin: .manual)],
                effectiveChannels: [EffectiveChannel(id: "ch1", role: "transverse", device: "0deg")],
                deviceScope: .channelScoped
            )
        )
        return try MeasurementTableCodec.encode(mapped: dataset)
    }

    private static func unmappedDatasetContent() throws -> StandardizedDatasetContent {
        let measurement = LoadedMeasurement(
            sourceFilePath: "raw.dat",
            format: .ppmsDAT,
            signals: [
                MeasurementColumn(
                    stableSourceKey: "c0", rawLabel: "Field", sourceColumnIndex: 0,
                    values: [-1.0, 0.0, 1.0], sourceUnit: .magneticField(.oersted),
                    physicalQuantityID: .externalMagneticField, instrumentChannelLabel: nil
                ),
                MeasurementColumn(
                    stableSourceKey: "c1", rawLabel: "Signal", sourceColumnIndex: 1,
                    values: [0.1, 0.2, 0.3], sourceUnit: .undeclared,
                    physicalQuantityID: nil, instrumentChannelLabel: nil
                ),
            ],
            rowCount: 3,
            diagnostics: [],
            rawMetadata: nil
        )
        return try MeasurementTableCodec.encode(measurement)
    }

    @Test("library query returns active samples including empty, provenance, unrecorded notes, filters, and conflicts")
    func querySamplesAndConflicts() throws {
        let w = try World(); defer { w.remove() }
        let srcMapped = try w.ingest(
            name: "dup.dat",
            data: Data("same-name-a".utf8),
            sampleUID: w.uidA,
            workflowID: "3w",
            workflowOrigin: .manual,
            conditions: ["temperature": ContextConditionValue(value: "70 K", origin: .manual)],
            measuredAt: "2026-05-01T10:00:00Z",
            measuredAtOrigin: .manual,
            channels: [EffectiveChannel(id: "ch1", role: "transverse", device: "0deg")]
        )
        _ = try w.service.standardizeSource(
            sourceID: srcMapped.sourceID,
            adapter: StaticTableAdapter(adapterID: "test_mapped@1", content: try Self.mappedDatasetContent()),
            operationID: "std-mapped",
            rootURL: w.library
        )

        // Conflict: same sample + same name + same measuredAt + different sha256
        _ = try w.ingest(
            name: "dup.dat",
            data: Data("same-name-b".utf8),
            sampleUID: w.uidA,
            workflowID: "3w",
            workflowOrigin: .rule,
            measuredAt: "2026-05-01T10:00:00Z",
            measuredAtOrigin: .rule
        )

        // Possible conflict: same sample + same name + different sha256 + missing measuredAt
        _ = try w.ingest(
            name: "notime.dat",
            data: Data("notime-a".utf8),
            sampleUID: w.uidA,
            measuredAt: nil,
            measuredAtOrigin: .unknown
        )
        _ = try w.ingest(
            name: "notime.dat",
            data: Data("notime-b".utf8),
            sampleUID: w.uidA,
            measuredAt: "2026-05-02T10:00:00Z",
            measuredAtOrigin: .manual
        )

        // Not a conflict: same name + different known measuredAt
        _ = try w.ingest(
            name: "ok.dat",
            data: Data("ok-a".utf8),
            sampleUID: w.uidB,
            measuredAt: "2026-05-01T10:00:00Z",
            measuredAtOrigin: .manual
        )
        _ = try w.ingest(
            name: "ok.dat",
            data: Data("ok-b".utf8),
            sampleUID: w.uidB,
            measuredAt: "2026-05-02T10:00:00Z",
            measuredAtOrigin: .manual
        )

        // Full query
        let res = try w.run(["query", "--library", w.library.path])
        #expect(res.exitCode == 0)
        let json = try JSONSerialization.jsonObject(with: Data(#require(res.output).utf8)) as! [String: Any]
        #expect(json["schema"] as? String == "spinlab.library-query/v1")

        let samples = json["samples"] as! [[String: Any]]
        #expect(samples.count == 3)
        let emptySample = try #require(samples.first { ($0["sampleUID"] as? String) == w.uidEmpty })
        #expect((emptySample["datasetCount"] as? Int) == 0)
        #expect((emptySample["sourceCount"] as? Int) == 0)

        let conflicts = json["conflicts"] as! [[String: Any]]
        #expect(conflicts.count == 2)
        #expect(conflicts.contains { ($0["kind"] as? String) == "conflict" && ($0["originalFileName"] as? String) == "dup.dat" })
        #expect(conflicts.contains {
            ($0["kind"] as? String) == "possibleConflictUnknownTime"
                && ($0["originalFileName"] as? String) == "notime.dat"
                && ($0["message"] as? String) == "可能冲突，时间未知"
        })

        let datasets = json["datasets"] as! [[String: Any]]
        #expect(datasets.count == 1)
        let dsConditions = datasets[0]["conditions"] as! [String: [String: Any]]
        #expect(dsConditions["temperature"]?["value"] as? String == "70 K")
        #expect(dsConditions["temperature"]?["origin"] as? String == "manual")

        let sourceOnly = json["sourceOnly"] as! [[String: Any]]
        let noTimeEntry = try #require(sourceOnly.first {
            ($0["originalFileName"] as? String) == "notime.dat" && (($0["measuredAt"] as? [String: Any])?["value"] is NSNull)
        })
        let noTimeVal = noTimeEntry["measuredAt"] as! [String: Any]
        #expect(noTimeVal["note"] as? String == "未记录")

        // Filter by --sample and --workflow
        let filtered = try w.run(["query", "--sample", "ZZ10", "--workflow", "3w", "--library", w.library.path])
        #expect(filtered.exitCode == 0)
        let filteredJSON = try JSONSerialization.jsonObject(with: Data(#require(filtered.output).utf8)) as! [String: Any]
        #expect((filteredJSON["samples"] as! [[String: Any]]).count == 1)
        #expect((filteredJSON["datasets"] as! [[String: Any]]).count == 1)

        // --out writes to file outside Library
        let outFile = w.outDir.appending(path: "query.json")
        let outRes = try w.run(["query", "--out", outFile.path, "--library", w.library.path])
        #expect(outRes.exitCode == 0)
        #expect(outRes.output == nil)
        #expect(FileManager.default.fileExists(atPath: outFile.path))

        // --out inside Library is refused
        let badOut = w.library.appending(path: "query.json")
        #expect(throws: Error.self) {
            _ = try w.run(["query", "--out", badOut.path, "--library", w.library.path])
        }
    }

    @Test("library export-table exports codec v2 and v1 tables with full metadata, SHA-256, and conflict reporting")
    func exportTableV2AndV1() throws {
        let w = try World(); defer { w.remove() }
        let srcV2 = try w.ingest(
            name: "v2.dat",
            data: Data("v2-bytes-a".utf8),
            sampleUID: w.uidA,
            workflowID: "3w",
            workflowOrigin: .manual,
            conditions: ["temperature": ContextConditionValue(value: "70 K", origin: .manual)],
            measuredAt: "2026-06-01T12:00:00Z",
            measuredAtOrigin: .manual
        )
        // Add a conflicting source for v2.dat
        _ = try w.ingest(
            name: "v2.dat",
            data: Data("v2-bytes-b".utf8),
            sampleUID: w.uidA,
            workflowID: "3w",
            workflowOrigin: .manual,
            measuredAt: "2026-06-01T12:00:00Z",
            measuredAtOrigin: .manual
        )
        let stdV2 = try w.service.standardizeSource(
            sourceID: srcV2.sourceID,
            adapter: StaticTableAdapter(adapterID: "test_mapped@1", content: try Self.mappedDatasetContent()),
            operationID: "std-v2",
            rootURL: w.library
        )
        let dsV2 = try #require(stdV2.datasetIDs.first)

        let exportV2Dir = w.outDir.appending(path: "exp-v2", directoryHint: .isDirectory)
        let resV2 = try w.run(["export-table", "--dataset", dsV2, "--out", exportV2Dir.path, "--library", w.library.path])
        #expect(resV2.exitCode == 0)

        let csvURL = exportV2Dir.appending(path: "table.csv")
        let metaURL = exportV2Dir.appending(path: "metadata.json")
        let csvData = try Data(contentsOf: csvURL)
        let meta = try JSONSerialization.jsonObject(with: Data(contentsOf: metaURL)) as! [String: Any]
        #expect(meta["schema"] as? String == "spinlab.library-export-table/v1")
        #expect(meta["tableSHA256"] as? String == AssetHashing.sha256Hex(csvData))
        #expect(meta["rowCount"] as? Int == 3)
        #expect(meta["columnCount"] as? Int == 3)
        #expect((meta["conflicts"] as! [[String: Any]]).count == 1)

        let csvLines = String(decoding: csvData, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
        #expect(csvLines.count == 4) // header + 3 rows

        let columns = meta["columns"] as! [[String: Any]]
        #expect(columns[0]["meaningConfirmed"] as? Bool == true)
        #expect(columns[0]["physicalQuantity"] as? String == "field")
        #expect(columns[0]["unit"] as? String == "T")
        #expect(columns[0]["sourceUnit"] as? String == "Oe")
        #expect(columns[0]["valueOrigin"] as? String == "setpoint")
        #expect(columns[1]["harmonic"] as? String == "3")
        #expect(columns[1]["component"] as? String == "x")
        #expect(columns[1]["amplitudeBasis"] as? String == "rms")
        #expect(columns[1]["valueOrigin"] as? String == "measured")
        #expect(columns[2]["meaningConfirmed"] as? Bool == false)

        // Codec v1 (legacyUnmapped)
        let srcV1 = try w.ingest(name: "v1.dat", data: Data("v1-bytes".utf8), sampleUID: w.uidB)
        let stdV1 = try w.service.standardizeSource(
            sourceID: srcV1.sourceID,
            adapter: StaticTableAdapter(adapterID: "test_unmapped@1", content: try Self.unmappedDatasetContent()),
            operationID: "std-v1",
            rootURL: w.library
        )
        let dsV1 = try #require(stdV1.datasetIDs.first)
        let exportV1Dir = w.outDir.appending(path: "exp-v1", directoryHint: .isDirectory)
        let resV1 = try w.run(["export-table", "--dataset", dsV1, "--out", exportV1Dir.path, "--library", w.library.path])
        #expect(resV1.exitCode == 0)
        let metaV1 = try JSONSerialization.jsonObject(with: Data(contentsOf: exportV1Dir.appending(path: "metadata.json"))) as! [String: Any]
        let colsV1 = metaV1["columns"] as! [[String: Any]]
        #expect(colsV1.allSatisfy { ($0["meaningConfirmed"] as? Bool) == false })

        // Refuse --out inside Library or containing Library
        #expect(throws: Error.self) {
            _ = try w.run(["export-table", "--dataset", dsV1, "--out", w.library.appending(path: "inside").path, "--library", w.library.path])
        }
        #expect(throws: Error.self) {
            _ = try w.run(["export-table", "--dataset", dsV1, "--out", w.base.path, "--library", w.library.path])
        }
        // Refuse missing dataset
        let missingDir = w.outDir.appending(path: "missing-ds", directoryHint: .isDirectory)
        #expect(throws: Error.self) {
            _ = try w.run(["export-table", "--dataset", "ds_missing", "--out", missingDir.path, "--library", w.library.path])
        }
        #expect(!FileManager.default.fileExists(atPath: missingDir.path))
    }

    @Test("library raw-file copies any source type/state, verifies SHA-256, and writes nothing on corruption")
    func rawFileCopyAndIntegrity() throws {
        let w = try World(); defer { w.remove() }
        let bytes = Data([0x00, 0x01, 0x02, 0xDE, 0xAD, 0xBE, 0xEF, 0x42])
        let src = try w.ingest(name: "opaque.bin", data: bytes, sampleUID: w.uidA)
        let outFile = w.outDir.appending(path: "copy.bin")

        let res = try w.run(["raw-file", "--source", src.sourceID, "--out", outFile.path, "--library", w.library.path])
        #expect(res.exitCode == 0)
        #expect(try Data(contentsOf: outFile) == bytes)
        let receipt = try JSONSerialization.jsonObject(with: Data(#require(res.output).utf8)) as! [String: Any]
        #expect(receipt["schema"] as? String == "spinlab.library-raw-file/v1")
        #expect(receipt["sha256"] as? String == AssetHashing.sha256Hex(bytes))
        #expect(receipt["verified"] as? Bool == true)

        // Tamper stored payload.bin and verify failure writes nothing to destination
        let storedPayload = w.library.appending(path: "storage/\(src.sourceID)/payload.bin")
        try Data("corrupted!".utf8).write(to: storedPayload)
        let badOut = w.outDir.appending(path: "should-not-exist.bin")
        #expect(throws: Error.self) {
            _ = try w.run(["raw-file", "--source", src.sourceID, "--out", badOut.path, "--library", w.library.path])
        }
        #expect(!FileManager.default.fileExists(atPath: badOut.path))
    }

    @Test("conflict detection reports missing SHA-256 digests instead of treating them as identical")
    func missingSHA256Conflicts() {
        let sameTimeMissing: [SourceReadMetadata] = [
            SourceReadMetadata(
                sourceID: "src_1", sampleUID: "u1", originalFileName: "a.dat",
                sha256: nil, workflowID: nil, workflowOrigin: .unknown,
                measuredAt: "2026-05-01T10:00:00Z", measuredAtOrigin: .manual, standardization: .pending
            ),
            SourceReadMetadata(
                sourceID: "src_2", sampleUID: "u1", originalFileName: "a.dat",
                sha256: nil, workflowID: nil, workflowOrigin: .unknown,
                measuredAt: "2026-05-01T10:00:00Z", measuredAtOrigin: .manual, standardization: .pending
            ),
        ]
        let detected = LibrarySourceConflictDetector.detect(in: sameTimeMissing)
        #expect(detected.count == 1)
        #expect(detected[0].kind == "conflict")

        let unknownTimeMissing: [SourceReadMetadata] = [
            SourceReadMetadata(
                sourceID: "src_3", sampleUID: "u1", originalFileName: "b.dat",
                sha256: nil, workflowID: nil, workflowOrigin: .unknown,
                measuredAt: nil, measuredAtOrigin: .unknown, standardization: .pending
            ),
            SourceReadMetadata(
                sourceID: "src_4", sampleUID: "u1", originalFileName: "b.dat",
                sha256: nil, workflowID: nil, workflowOrigin: .unknown,
                measuredAt: "2026-05-01T10:00:00Z", measuredAtOrigin: .manual, standardization: .pending
            ),
        ]
        let detectedUnknown = LibrarySourceConflictDetector.detect(in: unknownTimeMissing)
        #expect(detectedUnknown.count == 1)
        #expect(detectedUnknown[0].kind == "possibleConflictUnknownTime")
    }
}
