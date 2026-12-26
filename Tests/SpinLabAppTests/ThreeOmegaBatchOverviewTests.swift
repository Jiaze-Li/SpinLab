import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

@Suite("3ω batch screening overview and historical round isolation", .rulesGlobalState)
@MainActor
struct ThreeOmegaBatchOverviewTests {
    typealias R = P5bThreeOmegaStandardReadTests

    /// Builds a synthetic 2-temperature (30 K, 70 K) SR830 CSV with optional `range_wait_s` and controlled
    /// 2ω / 3ω amplitudes so Round 1 vs Round 2 and 0° vs 30° produce distinct, predictable numbers.
    static func syntheticSR830CSV(
        v2Scale: Double,
        v3Scale: Double,
        temps: [String] = ["30", "70"],
        includeRangeWait: Bool = true
    ) -> Data {
        let fields = R.fieldsOe(steps: 10)
        let s = R.signals(fields)
        let header = P5aSlicingTests.header + (includeRangeWait ? ["range_wait_s"] : [])
        var lines = [header.joined(separator: ",")]
        for (tIndex, temp) in temps.enumerated() {
            let tNum = Double(temp) ?? 30
            let tFactor = tNum > 50 ? 1.0 : 0.6
            for (row, field) in fields.enumerated() {
                let cells = header.map { name -> String in
                    switch name {
                    case "target_angle_deg", "measured_angle_deg", "angle_index": return "0"
                    case "temperature_index": return String(tIndex)
                    case "target_temperature_k": return temp
                    case "temperature_k": return temp + ".01"
                    case "loop": return "1"
                    case "point": return String(row)
                    case "points_per_loop": return String(fields.count)
                    case "harmonic_pass": return "0"
                    case "target_field_oe", "measured_field_oe": return R.g(field)
                    case "field_status", "temperature_status": return "stable"
                    case "6221_measurement_condition": return "ON / sine setpoint 1.0 mA RMS / 317.3 Hz"
                    case "6221_output_on": return "True"
                    case "6221_current_rms_ma": return "1.0"
                    case "6221_frequency_hz": return "317.3"
                    case "sr830_8_harmonic": return "1"
                    case "sr830_9_harmonic": return "2"
                    case "sr830_10_harmonic": return "3"
                    case "sr830_8_x_v": return R.g(s.v1[row])
                    case "sr830_9_y_v": return R.g(s.v3[row] * v2Scale * tFactor)
                    case "sr830_10_x_v": return R.g(s.v3[row] * v3Scale * tFactor)
                    case "sr830_9_x_v", "sr830_10_y_v": return "0"
                    case "range_wait_s": return "0.5"
                    default: return "1.5"
                    }
                }
                lines.append(cells.joined(separator: ","))
            }
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    @Test("Same sample with two rounds at identical T/I/f/angle separates This Import, Historical, and Merged")
    func twoRoundsHistoricalIsolation() throws {
        let e = try P2a.makeEnv(enabled: ["3w", "RT"]); defer { P2a.cleanup(e) }
        try P2a.writeBook(e, RTFixtures.defaultBookText())
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "t526iso_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: e.root) == .writable)
        defer { lease.release(); try? FileManager.default.removeItem(at: lockDir) }
        e.service.writeLease = lease

        func ingestCSV(sampleUID: String, name: String, device: String, v2: Double, v3: Double) throws -> String {
            let file = try WP1SourceIngestTests.writeFile(Self.syntheticSR830CSV(v2Scale: v2, v3Scale: v3), name: name)
            let src = try e.service.ingestSource(
                SourceIngestRequest(
                    sourceFileURL: file, targetSampleUID: sampleUID, operationID: UUID().uuidString,
                    context: SourceContextInput(
                        workflowID: "3w", workflowOrigin: .manual,
                        conditions: [ConditionFieldCatalog.deviceID: ContextConditionValue(value: device, origin: .manual)]
                    ),
                    effectiveChannels: nil
                ), rootURL: e.root
            ).sourceID
            _ = try P2a.standardize(e, src, name: name, adapter: DelimitedTextStandardizationAdapter())
            return src
        }

        // Round 1 (Historical): PN501 at 0deg & 30deg, 30 K & 70 K, 1 mA, 317.3 Hz — small 3ω delta (+100 nV).
        let r1_0 = try ingestCSV(sampleUID: e.s.uidA, name: "PPMS_20261201_100000_full.csv", device: "0deg", v2: 1.0, v3: 2.0)
        let r1_30 = try ingestCSV(sampleUID: e.s.uidA, name: "PPMS_20261201_110000_full.csv", device: "30deg", v2: 1.5, v3: 3.0)

        // Round 2 (This Import): same sample, same T/I/f/angle — larger 3ω delta (+500 nV), opposite 2ω sign.
        let r2_0 = try ingestCSV(sampleUID: e.s.uidA, name: "PPMS_20261215_100000_full.csv", device: "0deg", v2: -1.0, v3: 2.0)
        let r2_30 = try ingestCSV(sampleUID: e.s.uidA, name: "PPMS_20261215_110000_full.csv", device: "30deg", v2: -4.0, v3: 7.0)
        // Also single-direction sample PN502 in Round 2.
        let r2_b0 = try ingestCSV(sampleUID: e.s.uidB, name: "PPMS_20261215_120000_full.csv", device: "0deg", v2: 2.0, v3: 2.0)

        let recentSources: Set<String> = [r2_0, r2_30, r2_b0]
        let catalog = try e.service.listMeasurementCatalog(includeSourceOnly: false, rootURL: e.root)
        let resolve: (MeasurementCatalogEntry) throws -> ResolvedMeasurement = { entry in
            try e.service.resolveMeasurementInput(datasetID: entry.datasetID, rootURL: e.root)
        }

        // 1. Default when recentImportSourceIDs is set = activeRound ("This Import")
        let thisImport = ThreeOmegaBatchOverview.build(
            entries: catalog.datasets, recentImportSourceIDs: recentSources, requestedScope: nil, resolve: resolve
        )
        #expect(thisImport.activeScope == .activeRound)
        #expect(thisImport.scopeChoices.map(\.kind) == [.activeRound, .historical, .merged])
        #expect(thisImport.rows.count == 2)
        let rowAImport = try #require(thisImport.rows.first { $0.sampleKey == e.s.sampleA.id })
        #expect(!rowAImport.hasRepeats)
        #expect(rowAImport.sourceIDs == [r2_0, r2_30])
        let cond70Import = try #require(rowAImport.conditions.first { $0.conditionLabel.contains("70 K") })
        let d3Import = try #require(cond70Import.threeOmegaWA.deltaNV)
        let d2Import = try #require(cond70Import.twoOmegaWA.deltaNV)
        #expect(d3Import > 0 && d2Import < 0) // Round 2: positive 3ω delta, negative 2ω delta

        // Single-direction sample PN502 is non-comparable
        let rowBImport = try #require(thisImport.rows.first { $0.sampleKey == e.s.sampleB.id })
        #expect(rowBImport.conditions.allSatisfy { $0.threeOmegaWA.deltaNV == nil && $0.flags.contains("single direction") })

        // 2. Historical scope sees ONLY Round 1
        let historical = ThreeOmegaBatchOverview.build(
            entries: catalog.datasets, recentImportSourceIDs: recentSources, requestedScope: .historical, resolve: resolve
        )
        #expect(historical.activeScope == .historical)
        #expect(historical.rows.count == 1)
        let rowAHist = try #require(historical.rows.first)
        #expect(!rowAHist.hasRepeats)
        #expect(rowAHist.sourceIDs == [r1_0, r1_30])
        let cond70Hist = try #require(rowAHist.conditions.first { $0.conditionLabel.contains("70 K") })
        let d3Hist = try #require(cond70Hist.threeOmegaWA.deltaNV)
        let d2Hist = try #require(cond70Hist.twoOmegaWA.deltaNV)
        #expect(d3Hist > 0 && d3Import > d3Hist * 3) // Round 2 delta is 5x Round 1; no dilution
        #expect(d2Hist > 0 && d2Import < 0)         // Opposite 2ω sign proves Round 1 & Round 2 stay isolated

        // 3. Merged scope sees BOTH rounds together, flags repeats explicitly, and never averages them automatically
        let merged = ThreeOmegaBatchOverview.build(
            entries: catalog.datasets, recentImportSourceIDs: recentSources, requestedScope: .merged, resolve: resolve
        )
        let rowAMerged = try #require(merged.rows.first { $0.sampleKey == e.s.sampleA.id })
        #expect(rowAMerged.sourceIDs.count == 4)
        #expect(rowAMerged.hasRepeats)
        #expect(rowAMerged.conditions.allSatisfy { $0.flags.contains("repeats") })
        let cond70Merged = try #require(rowAMerged.conditions.first { $0.conditionLabel.contains("70 K") })
        #expect(cond70Merged.threeOmegaWA.deltaNV == nil)
        #expect(cond70Merged.threeOmegaWA.lowAngleValuesNV.count == 2)
        #expect(cond70Merged.threeOmegaWA.highAngleValuesNV.count == 2)
        #expect(cond70Merged.twoOmegaWA.deltaNV == nil)
        #expect(cond70Merged.twoOmegaWA.lowAngleValuesNV.count == 2)
        #expect(cond70Merged.twoOmegaWA.highAngleValuesNV.count == 2)

        // 4. Scoped handoff passes ONLY Round 2 Datasets to Workbench (no historical leakage)
        let reg = try #require(WorkbenchV2InputRegistry.registration(forWorkflowID: "3w"))
        let scopedHits = WorkbenchSampleHandoff.hits(
            in: catalog, sampleKey: e.s.sampleA.id, registration: reg, displayName: "3w", sourceIDs: rowAImport.sourceIDs
        )
        #expect(scopedHits.count == 4)
        let mergedHits = WorkbenchSampleHandoff.hits(
            in: catalog, sampleKey: e.s.sampleA.id, registration: reg, displayName: "3w", sourceIDs: nil
        )
        #expect(mergedHits.count == 8)
    }

    @Test("This Import tracks consecutive imports separately and survives restart")
    func recentImportConsecutiveAndRestart() async throws {
        let suiteName = "spinlab.test.recentImport.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let rootPath = "/tmp/spinlab-test-lib-\(UUID().uuidString)"

        func makeRuntime() -> WorkbenchSampleWorkTrackerRuntime {
            WorkbenchSampleWorkTrackerRuntime(
                hitsProvider: { [] },
                workflowColumnsProvider: { [] },
                chartLinkedBasenamesForSample: { _ in [] },
                libraryRootPathProvider: { rootPath },
                recentImportDefaults: defaults
            )
        }

        // Import 1: complete batch of 2 sources
        let rt1 = makeRuntime()
        rt1.recordRecentImport(sourceIDs: ["s1", "s2"], queueStillHasPending: false)
        #expect(rt1.recentImportSourceIDs == ["s1", "s2"])

        // Restart: fresh runtime reloads persisted This Import on first refresh
        let rt2 = makeRuntime()
        rt2.refresh(userInitiated: false)
        await rt2.refreshTask?.value
        #expect(rt2.recentImportSourceIDs == ["s1", "s2"])

        // Import 2: consecutive multi-file queue (2 Apply clicks) replaces Import 1
        rt2.recordRecentImport(sourceIDs: ["s3"], queueStillHasPending: true)
        #expect(rt2.recentImportSourceIDs == ["s3"])
        rt2.recordRecentImport(sourceIDs: ["s4"], queueStillHasPending: false)
        #expect(rt2.recentImportSourceIDs == ["s3", "s4"])

        // Import 3: single Apply after queue emptied replaces Import 2
        rt2.recordRecentImport(sourceIDs: ["s5"], queueStillHasPending: false)
        #expect(rt2.recentImportSourceIDs == ["s5"])
    }

    @Test("Partial missing 3ω keeps 2ω-only temperatures visible with accurate per-harmonic angles")
    func partialSignalUnionAndAngleLabels() throws {
        let e = try P2a.makeEnv(enabled: ["3w", "RT"]); defer { P2a.cleanup(e) }
        try P2a.writeBook(e, RTFixtures.defaultBookText())
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "t526union_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: e.root) == .writable)
        defer { lease.release(); try? FileManager.default.removeItem(at: lockDir) }
        e.service.writeLease = lease

        func ingest(name: String, device: String, v2: Double, v3: Double, temps: [String]) throws {
            let file = try WP1SourceIngestTests.writeFile(Self.syntheticSR830CSV(v2Scale: v2, v3Scale: v3, temps: temps), name: name)
            let src = try e.service.ingestSource(
                SourceIngestRequest(
                    sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                    context: SourceContextInput(
                        workflowID: "3w", workflowOrigin: .manual,
                        conditions: [ConditionFieldCatalog.deviceID: ContextConditionValue(value: device, origin: .manual)]
                    ),
                    effectiveChannels: nil
                ), rootURL: e.root
            ).sourceID
            _ = try P2a.standardize(e, src, name: name, adapter: DelimitedTextStandardizationAdapter())
        }

        // At 70 K, only 0deg and 30deg with 2ω & 3ω; at 30 K, only 0deg exists.
        try ingest(name: "PPMS_20261215_200000_full.csv", device: "0deg", v2: 1.0, v3: 2.0, temps: ["30", "70"])
        try ingest(name: "PPMS_20261215_210000_full.csv", device: "30deg", v2: 3.0, v3: 5.0, temps: ["70"])

        let catalog = try e.service.listMeasurementCatalog(includeSourceOnly: false, rootURL: e.root)
        let snapshot = ThreeOmegaBatchOverview.build(
            entries: catalog.datasets,
            recentImportSourceIDs: [],
            requestedScope: .merged
        ) { entry in
            try e.service.resolveMeasurementInput(datasetID: entry.datasetID, rootURL: e.root)
        }
        let row = try #require(snapshot.rows.first { $0.sampleKey == e.s.sampleA.id })
        let cond30 = try #require(row.conditions.first { $0.conditionLabel.contains("30 K") })
        let cond70 = try #require(row.conditions.first { $0.conditionLabel.contains("70 K") })

        #expect(cond30.angleSummary == "0° only")
        #expect(cond30.threeOmegaWA.anglesDeg == [0])
        #expect(cond30.twoOmegaWA.anglesDeg == [0])
        #expect(cond70.angleSummary == "30° − 0°")
        #expect(cond70.threeOmegaWA.anglesDeg == [0, 30])
        #expect(cond70.twoOmegaWA.anglesDeg == [0, 30])
        #expect(cond70.threeOmegaWA.deltaNV != nil)
        #expect(cond70.twoOmegaWA.deltaNV != nil)

        // Direct resolver test: drop 3ω (return error for harmonic==3) at 70 K only so 2ω-only condition MUST still appear.
        let partialSnapshot = ThreeOmegaBatchOverview.build(
            entries: catalog.datasets,
            recentImportSourceIDs: [],
            requestedScope: .merged
        ) { entry in
            let resolved = try e.service.resolveMeasurementInput(datasetID: entry.datasetID, rootURL: e.root)
            // Keep both harmonics for 30 K; remove 3ω X column from 70 K so 2ω-only condition MUST still appear.
            if case let .standardized(std) = resolved.table,
               let tempCol = std.columns.first(where: { $0.semantics?.quantity == .temperature }),
               let firstT = tempCol.values.first, abs(firstT - 70.0) < 1.0 {
                let filteredStd = StandardizedTableDataset(
                    loaderFormat: std.loaderFormat,
                    rowCount: std.rowCount,
                    columns: std.columns.filter { $0.semantics?.harmonic != .order(3) },
                    diagnostics: std.diagnostics,
                    rawMetadata: std.rawMetadata,
                    mappingProvenance: std.mappingProvenance,
                    effectiveContext: std.effectiveContext
                )
                return ResolvedMeasurement(
                    table: .standardized(filteredStd),
                    identity: resolved.identity,
                    workflowID: resolved.workflowID,
                    conditions: resolved.conditions,
                    effectiveChannels: resolved.effectiveChannels,
                    isSampleTrashed: resolved.isSampleTrashed,
                    sourceAvailability: resolved.sourceAvailability
                )
            }
            return resolved
        }
        let pRow = try #require(partialSnapshot.rows.first { $0.sampleKey == e.s.sampleA.id })
        #expect(pRow.conditions.contains { $0.conditionLabel.contains("30 K") })
        let p70 = try #require(pRow.conditions.first { $0.conditionLabel.contains("70 K") })
        #expect(!p70.threeOmegaWA.available && !p70.threeOmegaHFE.available)
        #expect(p70.flags.contains("no 3ω"))
        #expect(p70.twoOmegaWA.available && p70.twoOmegaWA.deltaNV != nil)
        #expect(p70.angleSummary == "30° − 0°")
        #expect(p70.twoOmegaWA.anglesDeg == [0, 30])
    }

    @Test("Switching harmonic recommends New Plot instead of overwriting another harmonic")
    func harmonicVariantPreventsCrossHarmonicReplaceRecommendation() {
        let inputs = [PlotInputKey(datasetID: "ds1", channelID: measurementFileChannelID)]
        let plot3w = FormalPlotSummary(
            plotID: "plot-3w", revision: 1, isStale: false, title: "R(3ω) vs Device",
            workflowLabel: "3ω", savedAt: Date(), inputs: inputs, sampleUIDs: ["u1"],
            sampleLabels: ["PN902"], batchLabels: ["PN902"], fileNames: ["f.csv"],
            channelSummary: measurementFileChannelID,
            variantKey: "3w_rahe_nomega_vs_device_v1|harmonic=3"
        )
        let subject2w = FormalPlotSaveSubject(
            inputs: Set(inputs), sampleUIDs: ["u1"], workflowLabel: "3ω",
            openedPlotID: "plot-3w",
            variantKey: "3w_rahe_nomega_vs_device_v1|harmonic=2"
        )
        #expect(FormalPlotRanker.recommend([plot3w], subject: subject2w) == .new)
        #expect(FormalPlotRanker.rank([plot3w], subject: subject2w).first?.relevance == .sharesDataset)

        let subject3w = FormalPlotSaveSubject(
            inputs: Set(inputs), sampleUIDs: ["u1"], workflowLabel: "3ω",
            openedPlotID: "plot-3w",
            variantKey: "3w_rahe_nomega_vs_device_v1|harmonic=3"
        )
        #expect(FormalPlotRanker.recommend([plot3w], subject: subject3w) == .replace(plotID: "plot-3w"))
    }

    /// Exports a synthetic V2 Library (with Historical Round 1 on PN901 + empty PN902/PN903) and a matching
    /// synthetic Round 2 multi-sample 123w folder for isolated native GUI acceptance.
    @Test(
        "Export synthetic multi-round 3ω GUI fixture (opt-in via SPINLAB_3W_BATCH_GUI_EXPORT_DIR)",
        .enabled(if: ProcessInfo.processInfo.environment["SPINLAB_3W_BATCH_GUI_EXPORT_DIR"] != nil, "SPINLAB_3W_BATCH_GUI_EXPORT_DIR not set")
    )
    func exportSyntheticBatchGUIFixture() throws {
        let outDir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPINLAB_3W_BATCH_GUI_EXPORT_DIR"]), isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let libOut = outDir.appending(path: "library", directoryHint: .isDirectory)
        let incomingOut = outDir.appending(path: "incoming_batch", directoryHint: .isDirectory)

        let e = try P2a.makeEnv(enabled: ["3w", "RT"]); defer { P2a.cleanup(e) }
        try P2a.writeBook(e, RTFixtures.defaultBookText())
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "t526gui_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: e.root) == .writable)
        defer { lease.release(); try? FileManager.default.removeItem(at: lockDir) }
        e.service.writeLease = lease

        let s901 = try AssetTestSupport.makeSample(store: e.s.store, root: e.root, batch: "PN901")
        _ = try AssetTestSupport.makeSample(store: e.s.store, root: e.root, batch: "PN902")
        _ = try AssetTestSupport.makeSample(store: e.s.store, root: e.root, batch: "PN903")

        // Seed Historical Round 1 for PN901 (0deg & 30deg, 30 K & 70 K)
        for (device, fname, v2, v3) in [
            ("0deg", "PPMS_20261201_100000_full.csv", 1.0, 2.0),
            ("30deg", "PPMS_20261201_110000_full.csv", 1.2, 2.6)
        ] {
            let file = try WP1SourceIngestTests.writeFile(Self.syntheticSR830CSV(v2Scale: v2, v3Scale: v3), name: fname)
            let src = try e.service.ingestSource(
                SourceIngestRequest(
                    sourceFileURL: file, targetSampleUID: try #require(s901.sampleUID), operationID: UUID().uuidString,
                    context: SourceContextInput(
                        workflowID: "3w", workflowOrigin: .manual,
                        conditions: [ConditionFieldCatalog.deviceID: ContextConditionValue(value: device, origin: .manual)]
                    ),
                    effectiveChannels: nil
                ), rootURL: e.root
            ).sourceID
            _ = try P2a.standardize(e, src, name: fname, adapter: DelimitedTextStandardizationAdapter())
        }
        _ = try e.s.store.syncIndexFromFilesystem(rootURL: e.root)
        try FileManager.default.copyItem(at: e.root, to: libOut)

        // Write Round 2 incoming folder (PN901 repeat + PN902 strong signal + PN903 single direction)
        let incomingSpecs: [(folder: String, run: String, nested: Bool, v2: Double, v3: Double)] = [
            ("PN901_SUB_0deg_123w", "PPMS_20261215_100000", true, -1.0, 2.0),
            ("PN901_SUB_30deg_123w", "PPMS_20261215_110000", true, -3.5, 6.5),
            ("PN902_SUB_0deg_123w", "PPMS_20261215_120000", false, 0.5, 3.0),
            ("PN902_SUB_30deg_123w", "PPMS_20261215_130000", true, 4.5, 9.0),
            ("PN903_SUB_0deg_123w", "PPMS_20261215_140000", true, 0.8, 1.8)
        ]
        for spec in incomingSpecs {
            let runDir = incomingOut.appending(path: "\(spec.folder)/\(spec.run)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
            let fullBytes = Self.syntheticSR830CSV(v2Scale: spec.v2, v3Scale: spec.v3)
            if spec.nested {
                let details = runDir.appending(path: "details", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: details, withIntermediateDirectories: true)
                try fullBytes.write(to: details.appending(path: "\(spec.run)_full.csv"))
                // Slim copy in run root (must be deduplicated by InboxImportFilterService)
                try Data("timestamp,target_temp_K\n".utf8).write(to: runDir.appending(path: "\(spec.run).csv"))
            } else {
                try fullBytes.write(to: runDir.appending(path: "\(spec.run).csv"))
            }
        // Run real InboxImportFilterService + SpinLabImportPipeline on incoming_batch so slim CSVs are
        // deduplicated and pending_imports.json is ready for Inbox Apply All in the isolated GUI launch.
        }
        let pending = withBundledRules { provider -> [SpinLabDomain.PendingImport] in
            let filter = InboxImportFilterService()
            let pipeline = SpinLabImportPipeline(
                workflowExtension: AMRPHEWorkflowExtension(),
                metadataExtension: AMRPHEMetadataExtension(ruleProvider: provider),
                ruleProvider: provider
            )
            let files = filter.scanMeasurementSourceFiles(
                from: [incomingOut],
                allowedFileExtensions: pipeline.supportedFileExtensions,
                ignoredFileExtensions: pipeline.ignoredFileExtensions
            )
            return pipeline.importFiles(files.map { ImportedMeasurementFile(fileName: $0.lastPathComponent, sourceFileURL: $0, originalFileURL: $0) })
        }
        #expect(pending.count == 5)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(pending).write(to: outDir.appending(path: "pending_imports.json"))
    }

    // MARK: - #532 Synthetic Regression Reproductions

    private static func makeSyntheticEntry(
        datasetID: String,
        sourceID: String,
        sampleKey: String = "PN999",
        device: String
    ) -> MeasurementCatalogEntry {
        MeasurementCatalogEntry(
            datasetID: datasetID,
            datasetFormat: MeasurementTableCodec.format,
            revision: 1,
            sourceID: sourceID,
            sampleUID: "smp_\(sampleKey)",
            originalFileName: "\(datasetID).csv",
            workflowID: "3w",
            workflowOrigin: .manual,
            conditions: [
                ConditionFieldCatalog.deviceID: ContextConditionValue(value: device, origin: .manual)
            ],
            effectiveChannels: nil,
            datasetChannelIDs: [],
            measuredAt: nil,
            sampleDisplayName: sampleKey,
            batchID: sampleKey,
            substrate: "SRO110",
            sampleNumericTags: [:],
            growthLayers: nil,
            sampleKey: sampleKey,
            deviceGeometry: nil
        )
    }

    private static func makeSyntheticResolved(
        entry: MeasurementCatalogEntry,
        device: String,
        temperatureK: Double,
        currentMA: Double,
        frequencyHz: Double?,
        v2OffsetNV: Double?,
        v3OffsetNV: Double?,
        omitHighFieldPoints: Bool = false
    ) -> ResolvedMeasurement {
        // Symmetric field sweep across ±1.2 T. When omitHighFieldPoints == true, keep only |H| <= 0.65 * Hmax
        // (plus the ±1.2 T endpoints) so window average succeeds while high-field linear fit (|H| > 0.7 * Hmax)
        // has fewer than the minimum points and fails (v3omegaFit == nil).
        let fieldsT: [Double] = omitHighFieldPoints
            ? [-1.2, -0.5, -0.1, 0.0, 0.1, 0.5, 1.2, 0.5, 0.1, 0.0, -0.1, -0.5, -1.2]
            : [-1.2, -1.1, -1.0, -0.95, -0.9, -0.1, 0.0, 0.1, 0.9, 0.95, 1.0, 1.1, 1.2, 1.1, 1.0, 0.95, 0.9, 0.1, 0.0, -0.1, -0.9, -0.95, -1.0, -1.1, -1.2]

        let n = fieldsT.count
        let halfAsc = fieldsT.firstIndex(of: 1.2) ?? (n / 2)
        func makeSignal(offsetNV: Double) -> [Double] {
            let halfV = offsetNV * 1e-9
            // A square loop that switches between 0.9 T and 0.95 T and is closed above.
            return fieldsT.enumerated().map { idx, h in
                abs(h) > 0.9 ? (h > 0 ? halfV : -halfV) : (idx <= halfAsc ? -halfV : halfV)
            }
        }
        let v1 = fieldsT.map { $0 * 1e-4 }
        let v2 = v2OffsetNV.map { makeSignal(offsetNV: $0) }
        let v3 = v3OffsetNV.map { makeSignal(offsetNV: $0) }

        let fileChannel = measurementFileChannelID
        let confirmedChannels = [EffectiveChannel(id: fileChannel, role: nil)]
        var cols: [SemanticDatasetColumn] = [
            SemanticDatasetColumn(
                stableSourceKey: "temperature_k", sourceColumnIndex: 0, rawLabel: "temperature_k", instrumentChannelLabel: nil,
                values: Array(repeating: temperatureK, count: n),
                valueUnit: .temperature(.kelvin), sourceUnit: .temperature(.kelvin),
                semantics: MeasurementColumnSemantics(quantity: .temperature, role: nil, harmonic: .unspecified, component: nil, amplitudeBasis: nil, valueOrigin: .measured, channelSlot: fileChannel)
            ),
            SemanticDatasetColumn(
                stableSourceKey: "measured_field_oe", sourceColumnIndex: 1, rawLabel: "measured_field_oe", instrumentChannelLabel: nil,
                values: fieldsT,
                valueUnit: .magneticField(.tesla), sourceUnit: .magneticField(.oersted),
                semantics: MeasurementColumnSemantics(quantity: .externalMagneticField, role: .sweepAxis, harmonic: .unspecified, component: nil, amplitudeBasis: nil, valueOrigin: .measured, channelSlot: fileChannel)
            ),
            SemanticDatasetColumn(
                stableSourceKey: "6221_current_rms_ma", sourceColumnIndex: 2, rawLabel: "6221_current_rms_ma", instrumentChannelLabel: nil,
                values: Array(repeating: currentMA, count: n),
                valueUnit: .current(.milliampere), sourceUnit: .current(.milliampere),
                semantics: MeasurementColumnSemantics(quantity: .current, role: .excitation, harmonic: .unspecified, component: nil, amplitudeBasis: .rms, valueOrigin: .measured, channelSlot: fileChannel)
            ),
            SemanticDatasetColumn(
                stableSourceKey: "sr830_8_x_v", sourceColumnIndex: 3, rawLabel: "sr830_8_x_v", instrumentChannelLabel: "sr830_8",
                values: v1,
                valueUnit: .voltage(.volt), sourceUnit: .voltage(.volt),
                semantics: MeasurementColumnSemantics(quantity: .voltage, role: .transverse, harmonic: .order(1), component: .x, amplitudeBasis: .rms, valueOrigin: .measured, channelSlot: fileChannel)
            ),
        ]
        if let frequencyHz {
            cols.append(SemanticDatasetColumn(
                stableSourceKey: "6221_frequency_hz", sourceColumnIndex: cols.count, rawLabel: "6221_frequency_hz", instrumentChannelLabel: nil,
                values: Array(repeating: frequencyHz, count: n),
                valueUnit: .frequency(.hertz), sourceUnit: .frequency(.hertz),
                semantics: MeasurementColumnSemantics(quantity: .frequency, role: nil, harmonic: .unspecified, component: nil, amplitudeBasis: nil, valueOrigin: .measured, channelSlot: fileChannel)
            ))
        }
        if let v2 {
            cols.append(SemanticDatasetColumn(
                stableSourceKey: "sr830_9_y_v", sourceColumnIndex: cols.count, rawLabel: "sr830_9_y_v", instrumentChannelLabel: "sr830_9",
                values: v2,
                valueUnit: .voltage(.volt), sourceUnit: .voltage(.volt),
                semantics: MeasurementColumnSemantics(quantity: .voltage, role: .transverse, harmonic: .order(2), component: .y, amplitudeBasis: .rms, valueOrigin: .measured, channelSlot: fileChannel)
            ))
        }
        if let v3 {
            cols.append(SemanticDatasetColumn(
                stableSourceKey: "sr830_10_x_v", sourceColumnIndex: cols.count, rawLabel: "sr830_10_x_v", instrumentChannelLabel: "sr830_10",
                values: v3,
                valueUnit: .voltage(.volt), sourceUnit: .voltage(.volt),
                semantics: MeasurementColumnSemantics(quantity: .voltage, role: .transverse, harmonic: .order(3), component: .x, amplitudeBasis: .rms, valueOrigin: .measured, channelSlot: fileChannel)
            ))
        }

        let ctx = EffectiveContextSnapshot(
            workflowID: "3w",
            conditions: entry.conditions,
            effectiveChannels: confirmedChannels,
            deviceScope: .singleDevice
        )
        let prov = MappingProvenanceSnapshot(
            profileID: "synthetic", profileVersion: 1, profileContentHash: "hash",
            profileSnapshotJSON: "{}", contextDigest: "digest", appliedAt: "2026-12-15T00:00:00Z"
        )
        let std = StandardizedTableDataset(
            loaderFormat: .delimitedText,
            rowCount: n,
            columns: cols,
            diagnostics: [],
            rawMetadata: nil,
            mappingProvenance: prov,
            effectiveContext: ctx
        )
        return ResolvedMeasurement(
            table: .standardized(std),
            identity: ResolvedMeasurementIdentity(
                datasetID: entry.datasetID, revision: entry.revision, sourceID: entry.sourceID,
                sampleUID: entry.sampleUID, originalFileName: entry.originalFileName
            ),
            workflowID: "3w",
            conditions: entry.conditionValues,
            effectiveChannels: confirmedChannels,
            isSampleTrashed: false,
            sourceAvailability: .available
        )
    }

    @Test("Scenario 1: Same T/I and 0°/30° with 2ω only at 17 Hz and 3ω only at 317.3 Hz produce distinct labeled rows and IDs")
    func scenario1DistinctFrequencyPerHarmonic() throws {
        let e2_0 = Self.makeSyntheticEntry(datasetID: "ds_2w_0", sourceID: "s1", device: "0deg")
        let e2_30 = Self.makeSyntheticEntry(datasetID: "ds_2w_30", sourceID: "s2", device: "30deg")
        let e3_0 = Self.makeSyntheticEntry(datasetID: "ds_3w_0", sourceID: "s3", device: "0deg")
        let e3_30 = Self.makeSyntheticEntry(datasetID: "ds_3w_30", sourceID: "s4", device: "30deg")
        let map: [String: ResolvedMeasurement] = [
            e2_0.datasetID: Self.makeSyntheticResolved(entry: e2_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 17.0, v2OffsetNV: 10, v3OffsetNV: nil),
            e2_30.datasetID: Self.makeSyntheticResolved(entry: e2_30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 17.0, v2OffsetNV: 35, v3OffsetNV: nil),
            e3_0.datasetID: Self.makeSyntheticResolved(entry: e3_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 20),
            e3_30.datasetID: Self.makeSyntheticResolved(entry: e3_30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 80),
        ]
        let snap = ThreeOmegaBatchOverview.build(
            entries: [e2_0, e2_30, e3_0, e3_30],
            recentImportSourceIDs: [],
            requestedScope: .merged
        ) { entry in
            try #require(map[entry.datasetID])
        }
        let row = try #require(snap.rows.first)
        #expect(row.conditions.count == 2)
        #expect(Set(row.conditions.map(\.id)).count == 2)
        let r17 = try #require(row.conditions.first { $0.conditionLabel.contains("17") })
        let r317 = try #require(row.conditions.first { $0.conditionLabel.contains("317") })
        #expect(r17.id != r317.id)
        #expect(r17.twoOmegaWA.available && r17.twoOmegaWA.deltaNV != nil)
        #expect(!r17.threeOmegaWA.available && !r17.threeOmegaHFE.available)
        #expect(r317.threeOmegaWA.available && r317.threeOmegaWA.deltaNV != nil)
        #expect(!r317.twoOmegaWA.available && !r317.twoOmegaHFE.available)
    }

    @Test("Scenario 2: Different current per harmonic, known vs unknown frequency, and reordered inputs keep stable IDs")
    func scenario2CurrentFrequencyUnknownAndOrderIndependence() throws {
        // 2a: Two harmonics differ only in current
        let c2_0 = Self.makeSyntheticEntry(datasetID: "c2_0", sourceID: "c1", device: "0deg")
        let c2_30 = Self.makeSyntheticEntry(datasetID: "c2_30", sourceID: "c2", device: "30deg")
        let c3_0 = Self.makeSyntheticEntry(datasetID: "c3_0", sourceID: "c3", device: "0deg")
        let c3_30 = Self.makeSyntheticEntry(datasetID: "c3_30", sourceID: "c4", device: "30deg")
        let cmap: [String: ResolvedMeasurement] = [
            c2_0.datasetID: Self.makeSyntheticResolved(entry: c2_0, device: "0deg", temperatureK: 70.0, currentMA: 0.5, frequencyHz: 317.3, v2OffsetNV: 10, v3OffsetNV: nil),
            c2_30.datasetID: Self.makeSyntheticResolved(entry: c2_30, device: "30deg", temperatureK: 70.0, currentMA: 0.5, frequencyHz: 317.3, v2OffsetNV: 20, v3OffsetNV: nil),
            c3_0.datasetID: Self.makeSyntheticResolved(entry: c3_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 30),
            c3_30.datasetID: Self.makeSyntheticResolved(entry: c3_30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 60),
        ]
        let cSnap = ThreeOmegaBatchOverview.build(
            entries: [c2_0, c2_30, c3_0, c3_30], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(cmap[$0.datasetID]) }
        let cSnapRev = ThreeOmegaBatchOverview.build(
            entries: [c3_30, c3_0, c2_30, c2_0], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(cmap[$0.datasetID]) }
        let cRow = try #require(cSnap.rows.first)
        let cRowRev = try #require(cSnapRev.rows.first)
        #expect(cRow.conditions.count == 2)
        #expect(Set(cRow.conditions.map(\.id)).count == 2)
        #expect(cRow.conditions.map(\.id) == cRowRev.conditions.map(\.id))
        #expect(cRow.conditions.contains { $0.conditionLabel.contains("500") })
        #expect(cRow.conditions.contains { $0.conditionLabel.contains("1e+03") || $0.conditionLabel.contains("1000") })

        // 2b: Known vs unknown frequency coexist
        let u2_0 = Self.makeSyntheticEntry(datasetID: "u2_0", sourceID: "u1", device: "0deg")
        let u3_0 = Self.makeSyntheticEntry(datasetID: "u3_0", sourceID: "u2", device: "0deg")
        let umap: [String: ResolvedMeasurement] = [
            u2_0.datasetID: Self.makeSyntheticResolved(entry: u2_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: 10, v3OffsetNV: nil),
            u3_0.datasetID: Self.makeSyntheticResolved(entry: u3_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: nil, v2OffsetNV: nil, v3OffsetNV: 20),
        ]
        let uSnap = ThreeOmegaBatchOverview.build(
            entries: [u2_0, u3_0], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(umap[$0.datasetID]) }
        let uRow = try #require(uSnap.rows.first)
        #expect(uRow.conditions.count == 2)
        #expect(uRow.conditions.contains { $0.conditionLabel.contains("freq unknown") })
        #expect(uRow.conditions.contains { $0.conditionLabel.contains("317") })
    }

    @Test("Scenario 3: 70.0/70.4 K (+10 nV) and 70.6/70.6 K (-90 nV) remain two distinct rows with exact deltas")
    func scenario3TemperatureBoundaryNoMeanRematchDrop() throws {
        let p1_0 = Self.makeSyntheticEntry(datasetID: "p1_0", sourceID: "p1", device: "0deg")
        let p1_30 = Self.makeSyntheticEntry(datasetID: "p1_30", sourceID: "p2", device: "30deg")
        let p2_0 = Self.makeSyntheticEntry(datasetID: "p2_0", sourceID: "p3", device: "0deg")
        let p2_30 = Self.makeSyntheticEntry(datasetID: "p2_30", sourceID: "p4", device: "30deg")
        let pmap: [String: ResolvedMeasurement] = [
            p1_0.datasetID: Self.makeSyntheticResolved(entry: p1_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 0),
            p1_30.datasetID: Self.makeSyntheticResolved(entry: p1_30, device: "30deg", temperatureK: 70.4, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10),
            p2_0.datasetID: Self.makeSyntheticResolved(entry: p2_0, device: "0deg", temperatureK: 70.6, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 100),
            p2_30.datasetID: Self.makeSyntheticResolved(entry: p2_30, device: "30deg", temperatureK: 70.6, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10),
        ]
        let snap = ThreeOmegaBatchOverview.build(
            entries: [p1_0, p1_30, p2_0, p2_30], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(pmap[$0.datasetID]) }
        let row = try #require(snap.rows.first)
        #expect(row.conditions.count == 2)
        #expect(Set(row.conditions.map(\.id)).count == 2)
        let deltas = row.conditions.compactMap(\.threeOmegaWA.deltaNV).sorted()
        #expect(deltas.count == 2)
        #expect(abs(deltas[0] - (-90.0)) < 1.0)
        #expect(abs(deltas[1] - 10.0) < 1.0)
    }

    @Test("Scenario 4: 2ω only at 0° and 3ω only at 30° must not claim a 30° − 0° comparison")
    func scenario4CrossHarmonicAnglesNeverImplyComparison() throws {
        let e2_0 = Self.makeSyntheticEntry(datasetID: "x_2w_0", sourceID: "x1", device: "0deg")
        let e3_30 = Self.makeSyntheticEntry(datasetID: "x_3w_30", sourceID: "x2", device: "30deg")
        let map: [String: ResolvedMeasurement] = [
            e2_0.datasetID: Self.makeSyntheticResolved(entry: e2_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: 10, v3OffsetNV: nil),
            e3_30.datasetID: Self.makeSyntheticResolved(entry: e3_30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 50),
        ]
        let snap = ThreeOmegaBatchOverview.build(
            entries: [e2_0, e3_30], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(map[$0.datasetID]) }
        let row = try #require(snap.rows.first)
        #expect(row.conditions.count == 2)
        #expect(row.conditions.allSatisfy { !$0.angleSummary.contains("30° − 0°") && $0.flags.contains("single direction") })
        let cond2 = try #require(row.conditions.first { $0.twoOmegaWA.available })
        let cond3 = try #require(row.conditions.first { $0.threeOmegaWA.available })
        #expect(cond2.twoOmegaWA.deltaNV == nil && cond2.twoOmegaWA.anglesDeg == [0])
        #expect(cond2.threeOmegaWA.status == .unrecorded)
        #expect(cond3.threeOmegaWA.deltaNV == nil && cond3.threeOmegaWA.anglesDeg == [30])
        #expect(cond3.twoOmegaWA.status == .unrecorded)
    }

    @Test("Scenario 5: HFE fit failure with valid WA reports missing HFE and never mixes HFE/WA or disguises WA as HFE")
    func scenario5HFEFitFailureNeverLabelsWAAsHFE() throws {
        let e0 = Self.makeSyntheticEntry(datasetID: "h_0", sourceID: "h1", device: "0deg")
        let e30 = Self.makeSyntheticEntry(datasetID: "h_30", sourceID: "h2", device: "30deg")
        // 0deg omits high-field points so HFE fit fails (v3omegaFit == nil) while WA succeeds; 30deg has both.
        let mapOneFail: [String: ResolvedMeasurement] = [
            e0.datasetID: Self.makeSyntheticResolved(entry: e0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10, omitHighFieldPoints: true),
            e30.datasetID: Self.makeSyntheticResolved(entry: e30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 50, omitHighFieldPoints: false),
        ]
        let snapOne = ThreeOmegaBatchOverview.build(
            entries: [e0, e30], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(mapOneFail[$0.datasetID]) }
        let condOne = try #require(snapOne.rows.first?.conditions.first)
        #expect(condOne.threeOmegaWA.available && condOne.threeOmegaWA.deltaNV != nil)
        #expect(condOne.threeOmegaWA.actualMethod == .window)
        #expect(condOne.threeOmegaHFE.deltaNV == nil)
        #expect(condOne.threeOmegaHFE.status == .singleAngle)
        #expect(condOne.threeOmegaHFE.anglesDeg == [30.0])
        #expect(condOne.threeOmegaHFE.actualMethod == .highField)
        #expect(!condOne.threeOmegaHFE.usedFallback)
        #expect(condOne.threeOmegaHFE.missingFitAnglesDeg == [0.0])
        #expect(condOne.flags.contains("3ω HFE fit failed (0°)"))

        // Both fail HFE while WA succeeds.
        let mapBothFail: [String: ResolvedMeasurement] = [
            e0.datasetID: Self.makeSyntheticResolved(entry: e0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10, omitHighFieldPoints: true),
            e30.datasetID: Self.makeSyntheticResolved(entry: e30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 50, omitHighFieldPoints: true),
        ]
        let snapBoth = ThreeOmegaBatchOverview.build(
            entries: [e0, e30], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(mapBothFail[$0.datasetID]) }
        let condBoth = try #require(snapBoth.rows.first?.conditions.first)
        #expect(condBoth.threeOmegaWA.available && condBoth.threeOmegaWA.deltaNV != nil)
        #expect(condBoth.threeOmegaWA.actualMethod == .window)
        #expect(condBoth.threeOmegaHFE.deltaNV == nil)
        #expect(condBoth.threeOmegaHFE.status == .fitFailed)
        #expect(!condBoth.threeOmegaHFE.usedFallback)
        #expect(condBoth.threeOmegaHFE.missingFitAnglesDeg == [0.0, 30.0])
    }

    @Test("BatchOverview and SampleComparison agree on grouping and delta despite extra harmonics or missing HFE fits")
    func groupingInputSetConsistencyBetweenOverviewAndSampleComparison() throws {
        // 70.0 K 0° 2ω only, 70.4 K 0° 3ω 0 nV, 70.6 K 30° 3ω +10 nV, 71.0 K 0° 3ω +100 nV (fixed I, f, 0.5 K tolerance)
        let e2_70_0 = Self.makeSyntheticEntry(datasetID: "g_2w_700", sourceID: "gs1", device: "0deg")
        let e3_70_4 = Self.makeSyntheticEntry(datasetID: "g_3w_704", sourceID: "gs2", device: "0deg")
        let e3_70_6 = Self.makeSyntheticEntry(datasetID: "g_3w_706", sourceID: "gs3", device: "30deg")
        let e3_71_0 = Self.makeSyntheticEntry(datasetID: "g_3w_710", sourceID: "gs4", device: "0deg")
        let map: [String: ResolvedMeasurement] = [
            e2_70_0.datasetID: Self.makeSyntheticResolved(entry: e2_70_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: 15, v3OffsetNV: nil),
            e3_70_4.datasetID: Self.makeSyntheticResolved(entry: e3_70_4, device: "0deg", temperatureK: 70.4, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 0),
            e3_70_6.datasetID: Self.makeSyntheticResolved(entry: e3_70_6, device: "30deg", temperatureK: 70.6, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10),
            e3_71_0.datasetID: Self.makeSyntheticResolved(entry: e3_71_0, device: "0deg", temperatureK: 71.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 100),
        ]
        let entries = [e2_70_0, e3_70_4, e3_70_6, e3_71_0]
        let snap = ThreeOmegaBatchOverview.build(
            entries: entries, recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(map[$0.datasetID]) }
        let row = try #require(snap.rows.first)

        // Compare directly against SampleComparison on the 3ω sweeps
        let reader = ThreeOmegaStandardReader()
        let fitter = ThreeOmegaFitUseCase()
        let sweeps3: [ThreeOmegaFieldSweepResult] = try entries.compactMap { entry in
            let resolved = try #require(map[entry.datasetID])
            do {
                let reading = try reader.read(resolved, harmonic: 3)
                var fitted = fitter.process(signals: reading.signals)
                fitted.standardInput = reading.input
                fitted.sourceFilePath = entry.datasetID
                return fitted
            } catch ThreeOmegaStandardReadError.harmonicNotAvailable {
                return nil
            }
        }
        let cmpWA = ThreeOmegaSampleComparison.compute(sweeps: sweeps3, quantity: .rahe3omega, method: .window)
        #expect(cmpWA.comparableGroups.count == 1)
        let cmpGroup = try #require(cmpWA.comparableGroups.first)
        let cmpLo = try #require(cmpGroup.points.first { $0.angle == 0 }).value * cmpGroup.currentA * 1e9
        let cmpHi = try #require(cmpGroup.points.first { $0.angle == 30 }).value * cmpGroup.currentA * 1e9
        let cmpDeltaNV = cmpHi - cmpLo
        #expect(abs(cmpDeltaNV - 10.0) < 1.0)

        let ovComparable3WA = row.conditions.filter { $0.threeOmegaWA.status == .comparable }
        #expect(ovComparable3WA.count == 1)
        let ovDeltaNV = try #require(ovComparable3WA.first?.threeOmegaWA.deltaNV)
        #expect(abs(ovDeltaNV - cmpDeltaNV) < 1e-6, "BatchOverview delta \(ovDeltaNV) nV != SampleComparison delta \(cmpDeltaNV) nV")
        #expect(ovComparable3WA.first?.threeOmegaWA.sourceRefs == Set(cmpGroup.points.map(\.sourceRef)))

        // Also verify a missing-fit 3ω sweep (WA valid, HFE nil) at 70.0 K cannot shift the 3ω HFE grouping/delta
        let e3_70_0_noHFE = Self.makeSyntheticEntry(datasetID: "g_3w_700_nohfe", sourceID: "gs5", device: "0deg")
        var mapHFE = map
        mapHFE.removeValue(forKey: e2_70_0.datasetID)
        mapHFE[e3_70_0_noHFE.datasetID] = Self.makeSyntheticResolved(
            entry: e3_70_0_noHFE, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3,
            v2OffsetNV: nil, v3OffsetNV: 5, omitHighFieldPoints: true
        )
        let entriesHFE = [e3_70_0_noHFE, e3_70_4, e3_70_6, e3_71_0]
        let snapHFE = ThreeOmegaBatchOverview.build(
            entries: entriesHFE, recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(mapHFE[$0.datasetID]) }
        let sweeps3HFE: [ThreeOmegaFieldSweepResult] = try entriesHFE.compactMap { entry in
            let resolved = try #require(mapHFE[entry.datasetID])
            let reading = try reader.read(resolved, harmonic: 3)
            var fitted = fitter.process(signals: reading.signals)
            fitted.standardInput = reading.input
            fitted.sourceFilePath = entry.datasetID
            return fitted
        }
        let cmpHFE = ThreeOmegaSampleComparison.compute(sweeps: sweeps3HFE, quantity: .rahe3omega, method: .highField)
        #expect(cmpHFE.comparableGroups.count == 1)
        let cmpHFEGroup = try #require(cmpHFE.comparableGroups.first)
        let cmpHFEDeltaNV = (try #require(cmpHFEGroup.points.first { $0.angle == 30 }).value
            - (try #require(cmpHFEGroup.points.first { $0.angle == 0 }).value)) * cmpHFEGroup.currentA * 1e9
        #expect(abs(cmpHFEDeltaNV - 10.0) < 1.0)

        let ovComparable3HFE = try #require(snapHFE.rows.first).conditions.filter { $0.threeOmegaHFE.status == .comparable }
        #expect(ovComparable3HFE.count == 1)
        let ovHFEDeltaNV = try #require(ovComparable3HFE.first?.threeOmegaHFE.deltaNV)
        #expect(abs(ovHFEDeltaNV - cmpHFEDeltaNV) < 1e-6, "BatchOverview HFE delta \(ovHFEDeltaNV) nV != SampleComparison HFE delta \(cmpHFEDeltaNV) nV")
        #expect(ovComparable3HFE.first?.threeOmegaHFE.sourceRefs == Set(cmpHFEGroup.points.map(\.sourceRef)))

        // Inspect ALL condition rows of snapHFE (Finding F-625d3bc8):
        // Standalone HFE-only rows must report WA as .unaligned (never .unrecorded) when WA has real sources elsewhere;
        // WA rows without missing-fit items must report HFE as .unaligned; the WA row holding g_3w_700_nohfe must keep .fitFailed.
        let hfeSampleRow = try #require(snapHFE.rows.first)
        #expect(hfeSampleRow.conditions.count == 4, "Expected 2 WA rows + 2 standalone HFE rows, got \(hfeSampleRow.conditions.count)")
        for cond in hfeSampleRow.conditions {
            let hasWA = cond.threeOmegaWA.available
            let hasHFE = cond.threeOmegaHFE.available
            if !hasWA && hasHFE {
                #expect(cond.threeOmegaWA.status == .unaligned, "HFE-only standalone row '\(cond.conditionLabel)' mislabeled WA as \(cond.threeOmegaWA.status)")
            } else if hasWA && !hasHFE {
                if cond.threeOmegaWA.sourceRefs.contains(e3_70_0_noHFE.datasetID) {
                    #expect(cond.threeOmegaHFE.status == .fitFailed, "WA row containing missing-fit sweep must keep .fitFailed, got \(cond.threeOmegaHFE.status)")
                    #expect(cond.threeOmegaHFE.missingFitAnglesDeg == [0.0])
                } else {
                    #expect(cond.threeOmegaHFE.status == .unaligned, "WA-only row '\(cond.conditionLabel)' without missing fit mislabeled HFE as \(cond.threeOmegaHFE.status)")
                }
            }
        }
        let hfeNote = try #require(hfeSampleRow.statusNote)
        #expect(hfeNote.contains("unaligned"), "Sample note must mention unaligned rows: \(hfeNote)")
    }

    @Test("Sample-level read failures do not falsely mark unrelated unrecorded temperatures as readFailed")
    func readFailedVsUnrecordedAttributionPerCondition() throws {
        // Same sample, 3 temperatures:
        // - 70 K: normal 2ω and 3ω
        // - 100 K: normal 3ω, unrecorded 2ω
        // - 130 K: normal 3ω, corrupted 2ω (read failure attributable to 130 K? or unattributed file-level failure)
        // - extra entry: resolve failure (no parsed temperature)
        let e70_0 = Self.makeSyntheticEntry(datasetID: "rf_70_0", sourceID: "rs1", device: "0deg")
        let e70_30 = Self.makeSyntheticEntry(datasetID: "rf_70_30", sourceID: "rs2", device: "30deg")
        let e100_0 = Self.makeSyntheticEntry(datasetID: "rf_100_0", sourceID: "rs3", device: "0deg")
        let e100_30 = Self.makeSyntheticEntry(datasetID: "rf_100_30", sourceID: "rs4", device: "30deg")
        let eUnk = Self.makeSyntheticEntry(datasetID: "rf_unk", sourceID: "rs5", device: "0deg")

        let base130_0 = Self.makeSyntheticEntry(datasetID: "rf_130_0", sourceID: "rs6", device: "0deg")
        let resolved130Bad = Self.makeSyntheticResolved(entry: base130_0, device: "0deg", temperatureK: 130.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: 10, v3OffsetNV: 20)
        // Corrupt the 2ω column length so ThreeOmegaStandardReader throws a non-harmonicNotAvailable read error
        let corrupted130: ResolvedMeasurement = {
            guard case let .standardized(std) = resolved130Bad.table else { return resolved130Bad }
            let cols = std.columns.map { col -> SemanticDatasetColumn in
                guard col.semantics?.harmonic == .order(2) else { return col }
                return SemanticDatasetColumn(
                    stableSourceKey: col.stableSourceKey, sourceColumnIndex: col.sourceColumnIndex, rawLabel: col.rawLabel,
                    instrumentChannelLabel: col.instrumentChannelLabel,
                    values: Array(repeating: Double.nan, count: col.values.count),
                    valueUnit: col.valueUnit, sourceUnit: col.sourceUnit, semantics: col.semantics
                )
            }
            let badStd = StandardizedTableDataset(
                loaderFormat: std.loaderFormat, rowCount: std.rowCount, columns: cols,
                diagnostics: std.diagnostics, rawMetadata: std.rawMetadata,
                mappingProvenance: std.mappingProvenance, effectiveContext: std.effectiveContext
            )
            return ResolvedMeasurement(
                table: .standardized(badStd), identity: resolved130Bad.identity, workflowID: resolved130Bad.workflowID,
                conditions: resolved130Bad.conditions, effectiveChannels: resolved130Bad.effectiveChannels, isSampleTrashed: resolved130Bad.isSampleTrashed,
                sourceAvailability: resolved130Bad.sourceAvailability
            )
        }()

        let map: [String: ResolvedMeasurement] = [
            e70_0.datasetID: Self.makeSyntheticResolved(entry: e70_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: 10, v3OffsetNV: 20),
            e70_30.datasetID: Self.makeSyntheticResolved(entry: e70_30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: 30, v3OffsetNV: 60),
            e100_0.datasetID: Self.makeSyntheticResolved(entry: e100_0, device: "0deg", temperatureK: 100.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 20),
            e100_30.datasetID: Self.makeSyntheticResolved(entry: e100_30, device: "30deg", temperatureK: 100.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 50),
            base130_0.datasetID: corrupted130,
        ]
        enum SyntheticReadError: Error { case unreadableFile }
        let snap = ThreeOmegaBatchOverview.build(
            entries: [e70_0, e70_30, e100_0, e100_30, base130_0, eUnk],
            recentImportSourceIDs: [],
            requestedScope: .merged
        ) { entry in
            if entry.datasetID == eUnk.datasetID { throw SyntheticReadError.unreadableFile }
            return try #require(map[entry.datasetID])
        }
        let row = try #require(snap.rows.first)
        let cond70 = try #require(row.conditions.first { $0.conditionLabel.contains("70 K") })
        let cond100 = try #require(row.conditions.first { $0.conditionLabel.contains("100 K") })

        // 70 K is completely normal
        #expect(cond70.twoOmegaWA.status == .comparable)
        #expect(cond70.threeOmegaWA.status == .comparable)

        // 100 K MUST be .unrecorded (NOT falsely blamed as .readFailed by 130 K or eUnk!)
        #expect(cond100.twoOmegaWA.status == .unrecorded, "Expected 100 K 2ω status .unrecorded, got \(cond100.twoOmegaWA.status)")
        #expect(cond100.threeOmegaWA.status == .comparable)

        // Sample-level note must explicitly mention the read failure(s) so nothing is silently hidden
        let note = try #require(row.statusNote)
        #expect(note.contains("read failed"))
    }

    private static func corruptHarmonic(_ resolved: ResolvedMeasurement, order: Int) -> ResolvedMeasurement {
        guard case let .standardized(std) = resolved.table else { return resolved }
        let cols = std.columns.map { col -> SemanticDatasetColumn in
            guard col.semantics?.harmonic == .order(order) else { return col }
            return SemanticDatasetColumn(
                stableSourceKey: col.stableSourceKey, sourceColumnIndex: col.sourceColumnIndex, rawLabel: col.rawLabel,
                instrumentChannelLabel: col.instrumentChannelLabel,
                values: Array(repeating: Double.nan, count: col.values.count),
                valueUnit: col.valueUnit, sourceUnit: col.sourceUnit, semantics: col.semantics
            )
        }
        let badStd = StandardizedTableDataset(
            loaderFormat: std.loaderFormat, rowCount: std.rowCount, columns: cols,
            diagnostics: std.diagnostics, rawMetadata: std.rawMetadata,
            mappingProvenance: std.mappingProvenance, effectiveContext: std.effectiveContext
        )
        return ResolvedMeasurement(
            table: .standardized(badStd), identity: resolved.identity, workflowID: resolved.workflowID,
            conditions: resolved.conditions, effectiveChannels: resolved.effectiveChannels, isSampleTrashed: resolved.isSampleTrashed,
            sourceAvailability: resolved.sourceAvailability
        )
    }

    private static func corruptHarmonic2(_ resolved: ResolvedMeasurement) -> ResolvedMeasurement {
        corruptHarmonic(resolved, order: 2)
    }

    @Test("Read-failure attribution respects current, frequency, unknown frequency, overlapping temp tolerances, and partial success")
    func readFailureAttributionBeyondTemperature() throws {
        // (a) Same temperature (70 K), different current (1 mA vs 2 mA)
        let a_ok0 = Self.makeSyntheticEntry(datasetID: "rfa_ok0", sourceID: "a1", device: "0deg")
        let a_ok30 = Self.makeSyntheticEntry(datasetID: "rfa_ok30", sourceID: "a2", device: "30deg")
        let a_bad = Self.makeSyntheticEntry(datasetID: "rfa_bad_2mA", sourceID: "a3", device: "0deg")
        let mapA: [String: ResolvedMeasurement] = [
            a_ok0.datasetID: Self.makeSyntheticResolved(entry: a_ok0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10),
            a_ok30.datasetID: Self.makeSyntheticResolved(entry: a_ok30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 30),
            a_bad.datasetID: Self.corruptHarmonic2(Self.makeSyntheticResolved(entry: a_bad, device: "0deg", temperatureK: 70.0, currentMA: 2.0, frequencyHz: 317.3, v2OffsetNV: 10, v3OffsetNV: 20)),
        ]
        let snapA = ThreeOmegaBatchOverview.build(
            entries: [a_ok0, a_ok30, a_bad], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(mapA[$0.datasetID]) }
        let rowA = try #require(snapA.rows.first)
        let condA1mA = try #require(rowA.conditions.first { $0.conditionLabel.contains("1e+03") || $0.conditionLabel.contains("1000") })
        let condA2mA = try #require(rowA.conditions.first { $0.conditionLabel.contains("2e+03") || $0.conditionLabel.contains("2000") })
        #expect(condA1mA.twoOmegaWA.status == .unrecorded, "2 mA failure must not mark 1 mA bucket as readFailed")
        #expect(condA2mA.twoOmegaWA.status == .readFailed, "2 mA failure should attribute to the 2 mA bucket")

        // (b) Same temperature (70 K) and current (1 mA), different frequency (317.3 Hz vs 17 Hz)
        let b_ok0 = Self.makeSyntheticEntry(datasetID: "rfb_ok0", sourceID: "b1", device: "0deg")
        let b_ok30 = Self.makeSyntheticEntry(datasetID: "rfb_ok30", sourceID: "b2", device: "30deg")
        let b_bad = Self.makeSyntheticEntry(datasetID: "rfb_bad_17Hz", sourceID: "b3", device: "0deg")
        let mapB: [String: ResolvedMeasurement] = [
            b_ok0.datasetID: Self.makeSyntheticResolved(entry: b_ok0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10),
            b_ok30.datasetID: Self.makeSyntheticResolved(entry: b_ok30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 30),
            b_bad.datasetID: Self.corruptHarmonic2(Self.makeSyntheticResolved(entry: b_bad, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 17.0, v2OffsetNV: 10, v3OffsetNV: 20)),
        ]
        let snapB = ThreeOmegaBatchOverview.build(
            entries: [b_ok0, b_ok30, b_bad], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(mapB[$0.datasetID]) }
        let rowB = try #require(snapB.rows.first)
        let condB317 = try #require(rowB.conditions.first { $0.conditionLabel.contains("317") })
        let condB17 = try #require(rowB.conditions.first { $0.conditionLabel.contains("17 Hz") })
        #expect(condB317.twoOmegaWA.status == .unrecorded, "17 Hz failure must not mark 317.3 Hz bucket as readFailed")
        #expect(condB17.twoOmegaWA.status == .readFailed, "17 Hz failure should attribute to the 17 Hz bucket")

        // (c) Known vs unknown frequency
        let c_ok0 = Self.makeSyntheticEntry(datasetID: "rfc_ok0", sourceID: "c1", device: "0deg")
        let c_ok30 = Self.makeSyntheticEntry(datasetID: "rfc_ok30", sourceID: "c2", device: "30deg")
        let c_bad = Self.makeSyntheticEntry(datasetID: "rfc_bad_unkF", sourceID: "c3", device: "0deg")
        let mapC: [String: ResolvedMeasurement] = [
            c_ok0.datasetID: Self.makeSyntheticResolved(entry: c_ok0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10),
            c_ok30.datasetID: Self.makeSyntheticResolved(entry: c_ok30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 30),
            c_bad.datasetID: Self.corruptHarmonic2(Self.makeSyntheticResolved(entry: c_bad, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: nil, v2OffsetNV: 10, v3OffsetNV: 20)),
        ]
        let snapC = ThreeOmegaBatchOverview.build(
            entries: [c_ok0, c_ok30, c_bad], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(mapC[$0.datasetID]) }
        let rowC = try #require(snapC.rows.first)
        let condC317 = try #require(rowC.conditions.first { $0.conditionLabel.contains("317") })
        let condCUnk = try #require(rowC.conditions.first { $0.conditionLabel.contains("freq unknown") })
        #expect(condC317.twoOmegaWA.status == .unrecorded, "unknown-frequency failure must not mark known-frequency bucket as readFailed")
        #expect(condCUnk.twoOmegaWA.status == .readFailed, "unknown-frequency failure should attribute to the unknown-frequency bucket")

        // (d) Overlapping adjacent temperature tolerances (70.0 K and 70.8 K; failure at 70.4 K matches both within ±0.5 K)
        let d_70_0 = Self.makeSyntheticEntry(datasetID: "rfd_70_0", sourceID: "d1", device: "0deg")
        let d_70_30 = Self.makeSyntheticEntry(datasetID: "rfd_70_30", sourceID: "d2", device: "30deg")
        let d_708_0 = Self.makeSyntheticEntry(datasetID: "rfd_708_0", sourceID: "d3", device: "0deg")
        let d_708_30 = Self.makeSyntheticEntry(datasetID: "rfd_708_30", sourceID: "d4", device: "30deg")
        let d_bad = Self.makeSyntheticEntry(datasetID: "rfd_bad_704", sourceID: "d5", device: "0deg")
        let mapD: [String: ResolvedMeasurement] = [
            d_70_0.datasetID: Self.makeSyntheticResolved(entry: d_70_0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10),
            d_70_30.datasetID: Self.makeSyntheticResolved(entry: d_70_30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 20),
            d_708_0.datasetID: Self.makeSyntheticResolved(entry: d_708_0, device: "0deg", temperatureK: 70.8, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 30),
            d_708_30.datasetID: Self.makeSyntheticResolved(entry: d_708_30, device: "30deg", temperatureK: 70.8, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 40),
            d_bad.datasetID: Self.corruptHarmonic2(Self.makeSyntheticResolved(entry: d_bad, device: "0deg", temperatureK: 70.4, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: 10, v3OffsetNV: nil)),
        ]
        let snapD = ThreeOmegaBatchOverview.build(
            entries: [d_70_0, d_70_30, d_708_0, d_708_30, d_bad], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(mapD[$0.datasetID]) }
        let rowD = try #require(snapD.rows.first)
        let condD70 = try #require(rowD.conditions.first { $0.conditionLabel.contains("70 K") })
        let condD708 = try #require(rowD.conditions.first { $0.conditionLabel.contains("70.8 K") })
        #expect(condD70.twoOmegaWA.status == .unrecorded, "Ambiguous 70.4 K failure must not silently attach to 70 K")
        #expect(condD708.twoOmegaWA.status == .unrecorded, "Ambiguous 70.4 K failure must not silently attach to 70.8 K")
        let noteD = try #require(rowD.statusNote)
        #expect(noteD.contains("ambiguous"), "Overlapping tolerance failure must be reported as ambiguous in statusNote: \(noteD)")
        #expect(noteD.contains("rfd_bad_704"))

        // (e) Partial success / partial failure within the same condition (symmetric for 2ω and 3ω)
        for failingHarmonic in [2, 3] {
            let survivingHarmonic = failingHarmonic == 2 ? 3 : 2
            let failLabel = "\(failingHarmonic)ω"
            let survLabel = "\(survivingHarmonic)ω"
            let e_ok0 = Self.makeSyntheticEntry(datasetID: "rfe_\(failingHarmonic)_ok0", sourceID: "e1_\(failingHarmonic)", device: "0deg")
            let e_bad30 = Self.makeSyntheticEntry(datasetID: "rfe_\(failingHarmonic)_bad30", sourceID: "e2_\(failingHarmonic)", device: "30deg")
            let mapE: [String: ResolvedMeasurement] = [
                e_ok0.datasetID: Self.makeSyntheticResolved(entry: e_ok0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: 15, v3OffsetNV: 20),
                e_bad30.datasetID: Self.corruptHarmonic(
                    Self.makeSyntheticResolved(entry: e_bad30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: 35, v3OffsetNV: 60),
                    order: failingHarmonic
                ),
            ]
            let snapE = ThreeOmegaBatchOverview.build(
                entries: [e_ok0, e_bad30], recentImportSourceIDs: [], requestedScope: .merged
            ) { try #require(mapE[$0.datasetID]) }
            let rowE = try #require(snapE.rows.first)
            // Independently grouped: failing harmonic has [0°] only, surviving harmonic has [0°, 30°].
            #expect(rowE.conditions.count == 2, "Expected 2 unaligned rows for \(failLabel) partial read failure, got \(rowE.conditions.count)")

            let partialRow = try #require(rowE.conditions.first {
                failingHarmonic == 2 ? $0.twoOmegaWA.available : $0.threeOmegaWA.available
            })
            let fullRow = try #require(rowE.conditions.first {
                survivingHarmonic == 2 ? $0.twoOmegaWA.available : $0.threeOmegaWA.available
            })

            let partialFailWA = failingHarmonic == 2 ? partialRow.twoOmegaWA : partialRow.threeOmegaWA
            let partialSurvWA = survivingHarmonic == 2 ? partialRow.twoOmegaWA : partialRow.threeOmegaWA
            let partialSurvHFE = survivingHarmonic == 2 ? partialRow.twoOmegaHFE : partialRow.threeOmegaHFE

            #expect(partialFailWA.status == .singleAngle)
            #expect(partialFailWA.available)
            #expect(partialFailWA.anglesDeg == [0])
            #expect(partialRow.flags.contains("\(failLabel) read failed"), "Partial failure in same condition must be flagged: \(partialRow.flags)")
            #expect(partialRow.flags.contains("\(survLabel) unaligned"), "Row with surviving \(survLabel) in another row must flag '\(survLabel) unaligned': \(partialRow.flags)")
            #expect(!partialRow.flags.contains("no \(survLabel)"), "Must never falsely claim 'no \(survLabel)': \(partialRow.flags)")
            #expect(partialSurvWA.status == .unaligned, "Expected \(survLabel) WA .unaligned, got \(partialSurvWA.status)")
            #expect(partialSurvHFE.status == .unaligned, "Expected \(survLabel) HFE .unaligned, got \(partialSurvHFE.status)")

            let fullSurvWA = survivingHarmonic == 2 ? fullRow.twoOmegaWA : fullRow.threeOmegaWA
            let fullFailWA = failingHarmonic == 2 ? fullRow.twoOmegaWA : fullRow.threeOmegaWA
            let fullFailHFE = failingHarmonic == 2 ? fullRow.twoOmegaHFE : fullRow.threeOmegaHFE

            #expect(fullSurvWA.status == .comparable)
            #expect(fullSurvWA.available)
            #expect(fullSurvWA.anglesDeg == [0, 30])
            #expect(fullSurvWA.deltaNV != nil)
            #expect(fullRow.flags.contains("\(failLabel) unaligned"), "Full \(survLabel) row must flag '\(failLabel) unaligned': \(fullRow.flags)")
            #expect(!fullRow.flags.contains("no \(failLabel)"), "Must never falsely claim 'no \(failLabel)': \(fullRow.flags)")
            #expect(fullFailWA.status == .unaligned, "Expected \(failLabel) WA .unaligned, got \(fullFailWA.status)")
            #expect(fullFailHFE.status == .unaligned, "Expected \(failLabel) HFE .unaligned, got \(fullFailHFE.status)")

            // Across ALL rows of the sample, neither harmonic is ever falsely described as absent or unrecorded.
            for cond in rowE.conditions {
                #expect(!cond.flags.contains("no 2ω"), "False 'no 2ω' on row \(cond.id): \(cond.flags)")
                #expect(!cond.flags.contains("no 3ω"), "False 'no 3ω' on row \(cond.id): \(cond.flags)")
                #expect(cond.twoOmegaWA.status != .unrecorded)
                #expect(cond.twoOmegaHFE.status != .unrecorded)
                #expect(cond.threeOmegaWA.status != .unrecorded)
                #expect(cond.threeOmegaHFE.status != .unrecorded)
            }
            let noteE = try #require(rowE.statusNote)
            #expect(noteE.contains("\(failLabel) read failed"), "Sample note must keep read failure: \(noteE)")
            #expect(noteE.contains("unaligned"), "Sample note must note unaligned groups: \(noteE)")
            #expect(!noteE.contains("not recorded"), "Sample note must not say 'not recorded': \(noteE)")
        }
    }

    @Test("Multi-angle partial HFE fit failure preserves valid 60° − 0° comparison and surfaces 30° failure")
    func multiAnglePartialHFEFitFailurePreservesValidComparison() throws {
        let e0 = Self.makeSyntheticEntry(datasetID: "ma_0", sourceID: "m1", device: "0deg")
        let e30 = Self.makeSyntheticEntry(datasetID: "ma_30", sourceID: "m2", device: "30deg")
        let e60 = Self.makeSyntheticEntry(datasetID: "ma_60", sourceID: "m3", device: "60deg")
        let map: [String: ResolvedMeasurement] = [
            e0.datasetID: Self.makeSyntheticResolved(entry: e0, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 10, omitHighFieldPoints: false),
            e30.datasetID: Self.makeSyntheticResolved(entry: e30, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 30, omitHighFieldPoints: true),
            e60.datasetID: Self.makeSyntheticResolved(entry: e60, device: "60deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 70, omitHighFieldPoints: false),
        ]
        let entries = [e0, e30, e60]
        let snap = ThreeOmegaBatchOverview.build(
            entries: entries, recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(map[$0.datasetID]) }
        let cond = try #require(snap.rows.first?.conditions.first)

        // WA succeeds for all three angles
        #expect(cond.threeOmegaWA.status == .comparable)
        #expect(cond.threeOmegaWA.anglesDeg == [0, 30, 60])
        #expect(cond.threeOmegaWA.actualMethod == .window)
        #expect(cond.threeOmegaWA.deltaNV != nil)

        // Compute SampleComparison directly for HFE parity
        let reader = ThreeOmegaStandardReader()
        let fitter = ThreeOmegaFitUseCase()
        let sweeps3: [ThreeOmegaFieldSweepResult] = try entries.map { entry in
            let reading = try reader.read(try #require(map[entry.datasetID]), harmonic: 3)
            var fitted = fitter.process(signals: reading.signals)
            fitted.standardInput = reading.input
            fitted.sourceFilePath = entry.datasetID
            return fitted
        }
        let cmpHFE = ThreeOmegaSampleComparison.compute(sweeps: sweeps3, quantity: .rahe3omega, method: .highField)
        let cmpGroup = try #require(cmpHFE.comparableGroups.first)
        let expectedDeltaNV = (try #require(cmpGroup.points.first { $0.angle == 60 }).value
            - (try #require(cmpGroup.points.first { $0.angle == 0 }).value)) * cmpGroup.currentA * 1e9

        // HFE MUST preserve valid 60° − 0° comparison AND explicitly surface the 30° failure
        #expect(cond.threeOmegaHFE.status == .comparable)
        #expect(cond.threeOmegaHFE.available)
        #expect(cond.threeOmegaHFE.actualMethod == .highField)
        #expect(!cond.threeOmegaHFE.usedFallback)
        #expect(cond.threeOmegaHFE.anglesDeg == [0, 60])
        #expect(cond.threeOmegaHFE.sourceRefs == Set(cmpGroup.points.map(\.sourceRef)))
        #expect(cond.threeOmegaHFE.missingFitAnglesDeg == [30.0])
        let actualDeltaNV = try #require(cond.threeOmegaHFE.deltaNV)
        #expect(abs(actualDeltaNV - expectedDeltaNV) < 1e-6)
        #expect(cond.flags.contains { $0.contains("3ω HFE fit failed") && $0.contains("30°") })

        // Fewer than 2 valid angles remaining (0° + failed 30°): no delta may be produced
        let snapTwo = ThreeOmegaBatchOverview.build(
            entries: [e0, e30], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(map[$0.datasetID]) }
        let condTwo = try #require(snapTwo.rows.first?.conditions.first)
        #expect(condTwo.threeOmegaHFE.deltaNV == nil)
        #expect(condTwo.threeOmegaHFE.missingFitAnglesDeg == [30.0])
        #expect(condTwo.flags.contains { $0.contains("3ω HFE fit failed") && $0.contains("30°") })

        // Repeats preserved with no automatic averaging when 30° fails HFE
        let e0Rep = Self.makeSyntheticEntry(datasetID: "ma_0_rep", sourceID: "m4", device: "0deg")
        var mapRep = map
        mapRep[e0Rep.datasetID] = Self.makeSyntheticResolved(entry: e0Rep, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3, v2OffsetNV: nil, v3OffsetNV: 18, omitHighFieldPoints: false)
        let snapRep = ThreeOmegaBatchOverview.build(
            entries: [e0, e0Rep, e30, e60], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(mapRep[$0.datasetID]) }
        let condRep = try #require(snapRep.rows.first?.conditions.first)
        #expect(condRep.threeOmegaHFE.status == .repeats)
        #expect(condRep.threeOmegaHFE.deltaNV == nil)
        #expect(condRep.threeOmegaHFE.lowAngleValuesNV.count == 2)
        #expect(condRep.threeOmegaHFE.missingFitAnglesDeg == [30.0])
    }

    @Test("Pure attributed read failure and mixed unrecorded + read failure emit consistent 2ω/3ω wording")
    func readFailureAndMixedStatusWordingSymmetry() throws {
        for targetHarmonic in [2, 3] {
            let label = "\(targetHarmonic)ω"
            let noFlag = "no \(label)"
            let failFlag = "\(label) read failed"
            let blanketUnrecorded = "\(label) not recorded"

            // (a) Pure attributed read failure: surviving other harmonic creates the condition bucket;
            //     target harmonic fails to read and has zero unrecorded entries.
            let pureEntry = Self.makeSyntheticEntry(datasetID: "pure_\(targetHarmonic)", sourceID: "p_\(targetHarmonic)", device: "0deg")
            let pureBase = Self.makeSyntheticResolved(
                entry: pureEntry, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3,
                v2OffsetNV: 10, v3OffsetNV: 20
            )
            let pureMap: [String: ResolvedMeasurement] = [
                pureEntry.datasetID: Self.corruptHarmonic(pureBase, order: targetHarmonic)
            ]
            let pureSnap = ThreeOmegaBatchOverview.build(
                entries: [pureEntry], recentImportSourceIDs: [], requestedScope: .merged
            ) { try #require(pureMap[$0.datasetID]) }
            let pureRow = try #require(pureSnap.rows.first)
            let pureCond = try #require(pureRow.conditions.first)
            let pureTargetWA = targetHarmonic == 2 ? pureCond.twoOmegaWA : pureCond.threeOmegaWA
            let pureTargetHFE = targetHarmonic == 2 ? pureCond.twoOmegaHFE : pureCond.threeOmegaHFE
            #expect(pureTargetWA.status == .readFailed)
            #expect(pureTargetHFE.status == .readFailed)
            #expect(pureCond.flags.contains(failFlag), "Expected \(failFlag) in \(pureCond.flags)")
            #expect(!pureCond.flags.contains(noFlag), "Must not emit \(noFlag) on read-failure row: \(pureCond.flags)")
            let pureNote = try #require(pureRow.statusNote)
            #expect(pureNote.contains(failFlag), "Expected \(failFlag) in statusNote: \(pureNote)")
            #expect(pureNote.contains("pure_\(targetHarmonic)"), "Expected dataset ref in statusNote: \(pureNote)")
            #expect(!pureNote.contains("not recorded"), "Pure read failure must never say 'not recorded': \(pureNote)")

            // (b) Mixed unrecorded + attributed read failure with no surviving sweeps for target harmonic.
            let badEntry = Self.makeSyntheticEntry(datasetID: "mix_bad_\(targetHarmonic)", sourceID: "mb_\(targetHarmonic)", device: "0deg")
            let unrecEntry = Self.makeSyntheticEntry(datasetID: "mix_unrec_\(targetHarmonic)", sourceID: "mu_\(targetHarmonic)", device: "30deg")
            let badResolved = Self.corruptHarmonic(
                Self.makeSyntheticResolved(
                    entry: badEntry, device: "0deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3,
                    v2OffsetNV: 10, v3OffsetNV: 20
                ),
                order: targetHarmonic
            )
            let unrecResolved = Self.makeSyntheticResolved(
                entry: unrecEntry, device: "30deg", temperatureK: 70.0, currentMA: 1.0, frequencyHz: 317.3,
                v2OffsetNV: targetHarmonic == 2 ? nil : 15,
                v3OffsetNV: targetHarmonic == 3 ? nil : 25
            )
            let mixMap: [String: ResolvedMeasurement] = [
                badEntry.datasetID: badResolved,
                unrecEntry.datasetID: unrecResolved,
            ]
            let mixSnap = ThreeOmegaBatchOverview.build(
                entries: [badEntry, unrecEntry], recentImportSourceIDs: [], requestedScope: .merged
            ) { try #require(mixMap[$0.datasetID]) }
            let mixRow = try #require(mixSnap.rows.first)
            let mixCond = try #require(mixRow.conditions.first)
            let mixTargetWA = targetHarmonic == 2 ? mixCond.twoOmegaWA : mixCond.threeOmegaWA
            #expect(mixTargetWA.status == .readFailed)
            #expect(mixCond.flags.contains(failFlag))
            #expect(!mixCond.flags.contains(noFlag))
            let mixNote = try #require(mixRow.statusNote)
            let mixParts = mixNote.components(separatedBy: " · ")
            #expect(mixNote.contains(failFlag), "Mixed state must report \(failFlag): \(mixNote)")
            #expect(mixNote.contains("mix_bad_\(targetHarmonic)"), "Mixed state must identify failed dataset: \(mixNote)")
            #expect(mixParts.contains("\(blanketUnrecorded) (1)"), "Mixed state must preserve unrecorded count cleanly: \(mixNote)")
            #expect(!mixParts.contains(blanketUnrecorded), "Mixed state must not emit blanket '\(blanketUnrecorded)': \(mixNote)")
        }
    }

    /// Why the standard reader has no excitation current for a Dataset; the overview must say the same.
    enum UnreadableCurrent: CaseIterable, Sendable { case noColumn, unconfirmedAmplitudeBasis }

    @Test("Known excitation current and a current the reader cannot read remain distinguishable", arguments: UnreadableCurrent.allCases)
    func unknownCurrentCoexistsWithKnownCurrent(_ unreadable: UnreadableCurrent) throws {
        let knownEntry = Self.makeSyntheticEntry(datasetID: "cur_known", sourceID: "cs1", device: "0deg")
        let missingEntry = Self.makeSyntheticEntry(datasetID: "cur_missing", sourceID: "cs2", device: "30deg")
        let knownResolved = Self.makeSyntheticResolved(
            entry: knownEntry, device: "0deg", temperatureK: 100.0, currentMA: 1.0, frequencyHz: 317.3,
            v2OffsetNV: nil, v3OffsetNV: 20
        )
        let baseMissing = Self.makeSyntheticResolved(
            entry: missingEntry, device: "30deg", temperatureK: 100.0, currentMA: 1.0, frequencyHz: 317.3,
            v2OffsetNV: nil, v3OffsetNV: 25
        )
        // Without the excitation current column, or without its confirmed peak/RMS convention, ThreeOmegaStandardReader
        // refuses the Dataset: its current is unknown (never filled with 0, never assumed to be RMS).
        let missingResolved: ResolvedMeasurement = {
            guard case let .standardized(std) = baseMissing.table else { return baseMissing }
            let cols = std.columns.compactMap { col -> SemanticDatasetColumn? in
                guard var semantics = col.semantics, semantics.quantity == .current, semantics.role == .excitation else { return col }
                guard unreadable == .unconfirmedAmplitudeBasis else { return nil }
                semantics.amplitudeBasis = nil
                return SemanticDatasetColumn(
                    stableSourceKey: col.stableSourceKey, sourceColumnIndex: col.sourceColumnIndex, rawLabel: col.rawLabel,
                    instrumentChannelLabel: col.instrumentChannelLabel, values: col.values,
                    valueUnit: col.valueUnit, sourceUnit: col.sourceUnit, semantics: semantics
                )
            }
            let badStd = StandardizedTableDataset(
                loaderFormat: std.loaderFormat, rowCount: std.rowCount, columns: cols,
                diagnostics: std.diagnostics, rawMetadata: std.rawMetadata,
                mappingProvenance: std.mappingProvenance, effectiveContext: std.effectiveContext
            )
            return ResolvedMeasurement(
                table: .standardized(badStd), identity: baseMissing.identity, workflowID: baseMissing.workflowID,
                conditions: baseMissing.conditions, effectiveChannels: baseMissing.effectiveChannels, isSampleTrashed: baseMissing.isSampleTrashed,
                sourceAvailability: baseMissing.sourceAvailability
            )
        }()
        let map: [String: ResolvedMeasurement] = [
            knownEntry.datasetID: knownResolved,
            missingEntry.datasetID: missingResolved,
        ]
        let snap = ThreeOmegaBatchOverview.build(
            entries: [knownEntry, missingEntry], recentImportSourceIDs: [], requestedScope: .merged
        ) { try #require(map[$0.datasetID]) }
        let row = try #require(snap.rows.first)
        #expect(row.conditions.count == 1)
        let cond = try #require(row.conditions.first)
        // Missing current must never be converted to 0 or included as a comparable point.
        #expect(cond.threeOmegaWA.status == .singleAngle)
        #expect(cond.threeOmegaWA.sourceRefs == Set([knownEntry.datasetID]))
        // Known-current row must display its current when an unknown-current failure coexists.
        #expect(cond.conditionLabel.contains("μA"), "Expected current label to disambiguate known vs unknown current: \(cond.conditionLabel)")
        // Read-failure note must explicitly label the missing current as unknown (never omit or fill 0).
        let note = try #require(row.statusNote)
        #expect(note.contains("current unknown"), "Expected 'current unknown' in statusNote: \(note)")
        #expect(note.contains(missingEntry.datasetID), "Expected failed dataset ref in statusNote: \(note)")
        #expect(!note.contains("0 μA"), "Must never fill missing current with 0: \(note)")
    }
}
