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
                    case "sr830_9_x_v": return R.g(s.v3[row] * v2Scale * tFactor)
                    case "sr830_10_x_v": return R.g(s.v3[row] * v3Scale * tFactor)
                    case "sr830_9_y_v", "sr830_10_y_v": return "0"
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
                    measuredAt: resolved.measuredAt,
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
        .enabled(if: ProcessInfo.processInfo.environment["SPINLAB_3W_BATCH_GUI_EXPORT_DIR"] != nil)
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
            let files = filter.importMeasurementFiles(
                from: [incomingOut],
                allowedFileExtensions: pipeline.supportedFileExtensions,
                ignoredFileExtensions: pipeline.ignoredFileExtensions
            )
            return pipeline.importFiles(files)
        }
        #expect(pending.count == 5)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(pending).write(to: outDir.appending(path: "pending_imports.json"))
    }
}
