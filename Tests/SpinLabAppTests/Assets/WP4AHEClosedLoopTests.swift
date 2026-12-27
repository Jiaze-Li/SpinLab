import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// WP4 (Task 11 batch B): AHE on standard Datasets — V1/V2 parity, channel isolation, the
/// `xy_curves_plot_v1` formal Plot lifecycle and its dependency protection. Isolated synthetic Libraries only.
@Suite("WP4 AHE closed loop")
struct WP4AHEClosedLoopTests {
    typealias T = AssetTestSupport
    typealias W = WP3CatalogTests
    typealias I = WP1SourceIngestTests

    struct Env {
        let base: W.Env
        let lease: LibraryWriteLease
        let lockDir: URL
        let bookDir: URL
        var s: T.Scenario { base.s }
        var service: LibraryAssetService { base.service }
    }

    static func makeEnv() throws -> Env {
        let base = try W.makeEnv()
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "wp4lease_\(UUID().uuidString)", directoryHint: .isDirectory)
        let bookDir = FileManager.default.temporaryDirectory.appending(path: "wp4book_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bookDir, withIntermediateDirectories: true)
        try RTFixtures.defaultBookText().write(to: bookDir.appending(path: MeasurementMappingBook.fileName), atomically: true, encoding: .utf8)
        base.service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: ["RT", "AHE"],
            loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: bookDir) },
            filenameRules: { FilenameRuleSet.empty() }
        )
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: base.s.root) == .writable)
        base.service.writeLease = lease
        return Env(base: base, lease: lease, lockDir: lockDir, bookDir: bookDir)
    }

    static func cleanup(_ e: Env) {
        e.lease.release()
        try? FileManager.default.removeItem(at: e.s.root)
        try? FileManager.default.removeItem(at: e.lockDir)
        try? FileManager.default.removeItem(at: e.bookDir)
    }

    /// Full 41-column PPMS Resistivity AHE sweep matching `ppms_resistivity_dat`.
    static func ahe41(seed: Double = 0, bridges: [Int] = [1, 2, 3], resistivityUnit: String = "Ohm") -> Data {
        var fields: [Double] = []
        var h = -20000.0
        while h < 20000 { fields.append(h); h += 1000 }
        fields.append(20000)
        var h2 = 20000.0
        while h2 > -20000 { fields.append(h2); h2 -= 1000 }
        fields.append(-20000)
        let header = RTFixtures.ppmsHeader(resistivityUnit: resistivityUnit)
        var lines = ["[Header]", "BYAPP, Resistivity, 2.1, 1.0", "[Data]", header.joined(separator: ",")]
        var state = -1.0
        for (index, field) in fields.enumerated() {
            let upSweep = index <= 40
            if upSweep, field >= 3000 { state = 1 }
            if !upSweep, field <= -3000 { state = -1 }
            var cells = Array(repeating: "", count: 41)
            cells[1] = String(index + 1)
            cells[3] = "10.0"
            cells[4] = String(field)
            for b in bridges {
                let value = Double(b) * 0.001 * field + (0.5 + 0.1 * Double(b)) * state + 100 * Double(b) + seed
                cells[7 + (b - 1) * 2] = "100"
                cells[19 + b - 1] = String(value)
            }
            lines.append(cells.joined(separator: ","))
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    @discardableResult
    static func storeAHE(
        _ e: Env, uid: String, name: String = "AHE_10K.dat", bytes: Data? = nil, workflow: String? = "ahe",
        channels: [String]? = ["ch1", "ch2", "ch3"], conditions: [String: String] = ["temperature": "10K"],
        measuredAt: String? = nil, standardize: Bool = true
    ) throws -> (sourceID: String, datasetIDs: [String]) {
        try W.store(e.base, uid: uid, name: name, bytes: bytes ?? ahe41(), workflow: workflow,
                    channels: channels, conditions: conditions, measuredAt: measuredAt, standardize: standardize)
    }

    /// The V2 hit of one stored Dataset, built exactly like the search does.
    static func hit(_ e: Env, datasetID: String) throws -> WorkflowMeasurementSearchHit {
        let hits = try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: e.s.root, libraryAccess: e.s.store, textTokens: [], numericTerms: [], displayNameByID: [:]
        )
        return try #require(hits.first { $0.id == datasetID })
    }

    static func selections(_ hit: WorkflowMeasurementSearchHit, channels: [AHEChannel]? = nil) -> [AHEPlotSelectionItem] {
        (channels ?? hit.channels.compactMap { AHEChannel(rawValue: $0) }).map {
            AHEPlotSelectionItem(
                sampleKey: hit.sampleKey, sourceFilePath: hit.measurementFilePath, channel: $0,
                conditions: hit.conditions, workflowID: hit.workflowID, sampleSubstrate: hit.sampleSubstrate,
                batchID: hit.batchID, hitID: hit.id, inputRef: hit.inputRef
            )
        }
    }

    static func resolver(_ e: Env) -> IngestAHESelectionsUseCase.StandardInputResolver {
        AHEWorkspaceStore.defaultStandardInputResolver(rootPath: e.s.root.path)
    }

    static func bits(_ values: [Double]) -> [UInt64] { values.map(\.bitPattern) }

    // MARK: AC8 — V1/V2 parity (same fixture, same loader, same science)

    @Test("V2 curves, metrics, units and conditions equal the V1 path bit for bit on the same fixture")
    func parityWithV1() throws {
        let e = try Self.makeEnv(); defer { Self.cleanup(e) }
        let stored = try Self.storeAHE(e, uid: e.s.uidA)
        let hit = try Self.hit(e, datasetID: stored.datasetIDs[0])
        let v2Selections = Self.selections(hit)
        let v2 = try IngestAHESelectionsUseCase().executeResolvingInputs(
            selections: v2Selections, resolveStandardInput: Self.resolver(e)
        )

        let file = try I.writeFile(Self.ahe41(), name: "AHE_10K.dat")
        let v1Selections = [AHEChannel.ch1, .ch2, .ch3].map {
            AHEPlotSelectionItem(sampleKey: hit.sampleKey, sourceFilePath: file.path, channel: $0, conditions: hit.conditions,
                                 workflowID: "ahe", sampleSubstrate: hit.sampleSubstrate, batchID: hit.batchID, hitID: file.path)
        }
        let v1 = try IngestAHESelectionsUseCase().execute(selections: v1Selections)

        #expect(v2.result.series.count == 3 && v1.series.count == 3)
        for (a, b) in zip(v2.result.series, v1.series) {
            #expect(Self.bits(a.x) == Self.bits(b.x) && Self.bits(a.y) == Self.bits(b.y))
            #expect(a.label == b.label && a.sampleID == b.sampleID)
            #expect(a.metadata["temperature"] == b.metadata["temperature"])
        }
        #expect(v2.result.defaultAxisMapping == v1.defaultAxisMapping && v2.result.warnings == v1.warnings)

        // Metrics through the unchanged science code.
        let m2 = ExtractAHEMetricsUseCase.extractPartialMetricsPerSeries(from: AHEBackgroundCorrectionUseCase().correctedSeries(v2.result.series)).metrics
        let m1 = ExtractAHEMetricsUseCase.extractPartialMetricsPerSeries(from: AHEBackgroundCorrectionUseCase().correctedSeries(v1.series)).metrics
        #expect(m2.count == m1.count)
        for (key, metric) in m1 {
            let other = try #require(m2[key])
            #expect(metric.hc?.bitPattern == other.hc?.bitPattern && metric.rAHE?.bitPattern == other.rAHE?.bitPattern)
        }
        // Identity of a V2 series is the Dataset ID, never a path.
        #expect(v2.result.series.allSatisfy { $0.sourceRef == stored.datasetIDs[0] })
        #expect(v2.resolvedInputs[stored.datasetIDs[0]]?.sampleUID == e.s.uidA)
    }

    // MARK: AC2+/AC8 — channel isolation

    @Test("A multi-target file never exposes another Sample's channel: B reads only its own bridge, unconfirmed channels read nothing")
    func channelIsolation() throws {
        let e = try Self.makeEnv(); defer { Self.cleanup(e) }
        let file = Self.ahe41()
        let a = try Self.storeAHE(e, uid: e.s.uidA, bytes: file, channels: ["ch1"])
        let b = try Self.storeAHE(e, uid: e.s.uidB, bytes: file, channels: ["ch3"])
        let u = try Self.storeAHE(e, uid: e.s.uidA, name: "unconfirmed.dat", bytes: file, channels: nil)
        #expect(u.datasetIDs.isEmpty)

        // Unconfirmed channels: a forged v2 selection without confirmed channels still reads nothing.
        let hitA = try Self.hit(e, datasetID: a.datasetIDs[0]), hitB = try Self.hit(e, datasetID: b.datasetIDs[0])
        #expect(hitA.channels == ["ch1"] && hitB.channels == ["ch3"])

        // Ask for every bridge on both hits: only the confirmed one yields a curve, the rest warn.
        let all: [AHEChannel] = [.ch1, .ch2, .ch3]
        let ra = try IngestAHESelectionsUseCase().executeResolvingInputs(selections: Self.selections(hitA, channels: all), resolveStandardInput: Self.resolver(e))
        let rb = try IngestAHESelectionsUseCase().executeResolvingInputs(selections: Self.selections(hitB, channels: all), resolveStandardInput: Self.resolver(e))
        #expect(ra.result.series.count == 1 && rb.result.series.count == 1)
        #expect(ra.result.series[0].metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey]?.contains("channel-1") == true)
        #expect(rb.result.series[0].metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey]?.contains("channel-3") == true)
        #expect(ra.result.warnings.filter { $0.contains("does not belong to this Sample") }.count == 2)
        #expect(Self.bits(ra.result.series[0].y) != Self.bits(rb.result.series[0].y))

        // A V2 selection can never be read through the path loader or without the Library seam.
        let noSeam = try IngestAHESelectionsUseCase().executeResolvingInputs(selections: Self.selections(hitA), resolveStandardInput: nil)
        #expect(noSeam.result.series.isEmpty)
    }

    @Test("Result candidates carry the Sample UID, Dataset and revision; a curve whose dataset was not read offers nothing")
    func candidatesBindToTheDataset() throws {
        let e = try Self.makeEnv(); defer { Self.cleanup(e) }
        let stored = try Self.storeAHE(e, uid: e.s.uidA, channels: ["ch1"])
        let hit = try Self.hit(e, datasetID: stored.datasetIDs[0])
        let selections = Self.selections(hit)
        let run = try IngestAHESelectionsUseCase().executeResolvingInputs(selections: selections, resolveStandardInput: Self.resolver(e))
        let corrected = AHEBackgroundCorrectionUseCase().correctedSeries(run.result.series)
        let metrics = ExtractAHEMetricsUseCase.extractPartialMetricsPerSeries(from: corrected).metrics
        let verdicts = BuildAHEResultCandidatesUseCase().execute(
            selections: selections, correctedSeries: corrected, metrics: metrics, resolvedInputs: run.resolvedInputs
        )
        guard case let .available(base)? = verdicts[hit.sampleKey] else { Issue.record("no candidate: \(verdicts)"); return }
        #expect(base.sources == [SampleResultSource(sampleUID: e.s.uidA, datasetID: stored.datasetIDs[0], revision: 1)])
        let missing = BuildAHEResultCandidatesUseCase().execute(selections: selections, correctedSeries: corrected, metrics: metrics, resolvedInputs: [:])
        guard case .unavailable? = missing[hit.sampleKey] else { Issue.record("expected unavailable"); return }
    }

    // MARK: AC8 — formal Plot lifecycle

    struct Saved {
        let content: StandardizedDatasetContent
        let inputs: [PlotInputRef]
        let capture: XYCurvesAnalysisCapture
    }

    /// Runs the real AHE ingestion/payload chain and encodes it exactly as the Workbench save does.
    @MainActor
    static func save(_ e: Env, hits: [WorkflowMeasurementSearchHit], title: String = "AHE test", channelsOf: ((WorkflowMeasurementSearchHit) -> [AHEChannel]?)? = nil) throws -> Saved {
        let selections = hits.flatMap { Self.selections($0, channels: channelsOf?($0)) }
        let run = try IngestAHESelectionsUseCase().executeResolvingInputs(selections: selections, resolveStandardInput: resolver(e))
        let capture = try #require(AHEWorkspaceStore.makeCapture(selections: selections, ingestion: run.result, resolvedInputs: run.resolvedInputs, libraryRootPath: e.s.root.path))
        let payloads = BuildAHEPlotPayloadUseCase().executePayloads(ingestion: run.result, title: title)
        let manifest = payloads.manifestPayload
        var bindings: [XYCurvesPlotCodec.CurveBinding] = []
        for curve in manifest.series {
            let identity = try #require(curve.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey])
            bindings.append(try #require(capture.bindings.first { $0.identityKey == identity }))
        }
        var seen = Set<PlotInputKey>(); var inputs: [PlotInputRef] = []
        for b in bindings {
            let key = PlotInputKey(datasetID: b.datasetID, channelID: b.channelID)
            guard seen.insert(key).inserted, let ref = capture.inputs.first(where: { $0.datasetID == b.datasetID && $0.channelID == b.channelID }) else { continue }
            inputs.append(ref)
        }
        let unit = WorkbenchMagneticFieldDisplayPolicy.preferredUnit(canonicalTeslaValues: run.result.series.flatMap(\.x))
        let content = try XYCurvesPlotCodec.encode(
            series: manifest.series, bindings: bindings, inputs: inputs, sampleUIDsByDataset: capture.sampleUIDsByDataset,
            png: Data([0x89, 0x50, 0x4E, 0x47]), title: title, resolvedTitle: title,
            xAxisLabel: manifest.axisMapping.xField, yAxisLabel: manifest.axisMapping.yField,
            science: .init(methodID: "ahe_ordinary_hall_linear_v1", fieldUnit: unit, minGapFraction: 0),
            display: TabRenderState(), showPlotGrid: false, legendAnchor: "", chartStyleOverrides: [:], globalPlotDefaults: [:],
            workflowID: "ahe", workflowLabel: "AHE", channelSummary: "ch1, ch2", savedAt: Date(), appVersion: "test"
        )
        return Saved(content: content, inputs: inputs, capture: capture)
    }

    func publish(_ e: Env, _ saved: Saved, op: String = UUID().uuidString) throws -> PlotCommitResult {
        try e.service.publishPlot(content: saved.content, inputs: saved.inputs, operationID: op, capturedRootURL: e.s.root, rootURL: e.s.root)
    }

    @MainActor
    @Test("Several channels of one Dataset publish as one Plot, list, reload bit for bit, and export from the stored curves")
    func publishReloadExport() throws {
        let e = try Self.makeEnv(); defer { Self.cleanup(e) }
        let stored = try Self.storeAHE(e, uid: e.s.uidA, channels: ["ch1", "ch2"])
        let hit = try Self.hit(e, datasetID: stored.datasetIDs[0])
        let saved = try Self.save(e, hits: [hit])
        #expect(Set(saved.inputs.map(\.channelID)) == ["ch1", "ch2"] && Set(saved.inputs.map(\.datasetID)).count == 1)
        let result = try publish(e, saved)
        #expect(result.revision == 1)

        let rows = try e.service.listPlots(rootURL: e.s.root)
        let row = try #require(rows.first)
        #expect(rows.count == 1 && row.record.format == XYCurvesPlotCodec.format && !row.isCorrupt)
        #expect(Set(row.inputs) == [PlotInputKey(datasetID: stored.datasetIDs[0], channelID: "ch1"), PlotInputKey(datasetID: stored.datasetIDs[0], channelID: "ch2")])
        #expect(row.sampleUIDs == [e.s.uidA])

        // One dependency row for the Dataset; the locator holds the channel list.
        let db = try #require(try LibraryAssetDatabase.open(rootURL: e.s.root, createIfMissing: false))
        let deps = try db.query("SELECT signal_locator FROM asset_dependencies WHERE consumer_asset_id = ? AND dependency_kind = 'live_input';", [.text(result.plotID)])
        #expect(deps.count == 1 && deps[0].string("signal_locator") == "[\"ch1\",\"ch2\"]")

        // Reload: numbers are bit-identical to what was saved, independent of the PNG.
        let loaded = try e.service.loadPlot(plotID: result.plotID, rootURL: e.s.root)
        let decoded = try XYCurvesPlotCodec.decode(files: loaded.files)
        let original = try XYCurvesPlotCodec.decode(files: Dictionary(uniqueKeysWithValues: saved.content.files.map { ($0.name, $0.data) }))
        #expect(decoded.series.count == original.series.count && decoded.series.count == 2)
        for (a, b) in zip(decoded.series, original.series) { #expect(Self.bits(a.x) == Self.bits(b.x) && Self.bits(a.y) == Self.bits(b.y)) }
        #expect(decoded.manifest.inputs.map(\.datasetRevision) == [1, 1] && decoded.manifest.curves.allSatisfy { $0.sampleUID == e.s.uidA })

        // Library summary through the registry.
        let summary = try #require(try FormalPlotLibrary(service: e.service).summaries(rootURL: e.s.root).first)
        #expect(summary.workflowLabel == "AHE" && summary.title == "AHE test" && summary.inputSet?.count == 2)
        #expect(summary.sampleUIDs == [e.s.uidA] && summary.fileNames == ["AHE_10K.dat"])

        // Export redraws from curves.bin alone.
        let output = try XYCurvesPlotCodec.render(stored: decoded, styleDefaults: [:])
        #expect(!output.pdfData.isEmpty && !output.imageData.isEmpty)
    }

    @MainActor
    @Test("Duplicate (Dataset, channel) inputs, a channel the Sample does not own, and mixed revisions are refused")
    func inputValidation() throws {
        let e = try Self.makeEnv(); defer { Self.cleanup(e) }
        let a = try Self.storeAHE(e, uid: e.s.uidA, channels: ["ch1"])
        let saved = try Self.save(e, hits: [try Self.hit(e, datasetID: a.datasetIDs[0])])
        let ref = saved.inputs[0]
        func tryPublish(_ inputs: [PlotInputRef]) -> Bool {
            (try? e.service.publishPlot(content: saved.content, inputs: inputs, operationID: UUID().uuidString, capturedRootURL: e.s.root, rootURL: e.s.root)) != nil
        }
        #expect(!tryPublish([ref, ref]))
        #expect(!tryPublish([PlotInputRef(datasetID: ref.datasetID, channelID: "ch2", revision: ref.revision)]))   // not confirmed for this Sample
        #expect(!tryPublish([ref, PlotInputRef(datasetID: ref.datasetID, channelID: "ch3", revision: ref.revision + 1)]))
        #expect(!tryPublish([PlotInputRef(datasetID: ref.datasetID, channelID: "ch1", revision: 9)]))
        #expect(try e.service.listPlots(rootURL: e.s.root).isEmpty)
        // A table Dataset cannot feed an AFM Plot, and an unknown format is refused.
        let afmContent = StandardizedDatasetContent(format: AFMPlotCodec.format, files: saved.content.files)
        #expect(throws: LibraryAssetError.self) {
            _ = try e.service.publishPlot(content: afmContent, inputs: [ref], operationID: UUID().uuidString, capturedRootURL: e.s.root, rootURL: e.s.root)
        }
        #expect(tryPublish([ref]))
    }

    @MainActor
    @Test("Replace keeps the Plot ID and moves the revision; swapping to other data switches dependencies atomically")
    func replaceAndSwap() throws {
        let e = try Self.makeEnv(); defer { Self.cleanup(e) }
        let a = try Self.storeAHE(e, uid: e.s.uidA, channels: ["ch1", "ch2"])
        let b = try Self.storeAHE(e, uid: e.s.uidB, channels: ["ch3"], conditions: ["temperature": "20K"])
        let savedA = try Self.save(e, hits: [try Self.hit(e, datasetID: a.datasetIDs[0])])
        let first = try publish(e, savedA)
        let keysA = (try e.service.listPlots(rootURL: e.s.root))[0].inputs

        // Same data, new content (a different title): same-set update.
        let again = try Self.save(e, hits: [try Self.hit(e, datasetID: a.datasetIDs[0])], title: "Renamed")
        let second = try e.service.updatePlot(
            plotID: first.plotID, expectedPlotRevision: 1, expectedUpstream: keysA, newInputs: again.inputs, mode: .sameSet,
            content: again.content, operationID: UUID().uuidString, capturedRootURL: e.s.root, rootURL: e.s.root
        )
        #expect(second.plotID == first.plotID && second.revision == 2)
        let reread = try XYCurvesPlotCodec.decode(files: try e.service.loadPlot(plotID: first.plotID, rootURL: e.s.root).files)
        #expect(reread.manifest.title == "Renamed")
        // A same-set update that drops a channel is refused (it would silently change the Plot's data).
        let one = try Self.save(e, hits: [try Self.hit(e, datasetID: a.datasetIDs[0])], channelsOf: { _ in [.ch1] })
        #expect(throws: LibraryAssetError.self) {
            _ = try e.service.updatePlot(plotID: first.plotID, expectedPlotRevision: 2, expectedUpstream: keysA, newInputs: one.inputs, mode: .sameSet,
                                         content: one.content, operationID: UUID().uuidString, capturedRootURL: e.s.root, rootURL: e.s.root)
        }
        // A stale expected revision is refused too.
        #expect(throws: LibraryAssetError.self) {
            _ = try e.service.updatePlot(plotID: first.plotID, expectedPlotRevision: 1, expectedUpstream: keysA, newInputs: again.inputs, mode: .sameSet,
                                         content: again.content, operationID: UUID().uuidString, capturedRootURL: e.s.root, rootURL: e.s.root)
        }
        // Swap to the other Sample's Dataset.
        let savedB = try Self.save(e, hits: [try Self.hit(e, datasetID: b.datasetIDs[0])])
        let swapped = try e.service.updatePlot(
            plotID: first.plotID, expectedPlotRevision: 2, expectedUpstream: keysA, newInputs: savedB.inputs, mode: .manualSwap,
            content: savedB.content, operationID: UUID().uuidString, capturedRootURL: e.s.root, rootURL: e.s.root
        )
        #expect(swapped.revision == 3)
        let row = try #require(try e.service.listPlots(rootURL: e.s.root).first)
        #expect(row.inputs == [PlotInputKey(datasetID: b.datasetIDs[0], channelID: "ch3")] && row.sampleUIDs == [e.s.uidB])
    }

    @MainActor
    @Test("A Dataset correction marks the Plot stale; deleting the Dataset or Source is refused while a Plot depends on it; the Plot can be deleted")
    func staleAndDependencyProtection() throws {
        let e = try Self.makeEnv(); defer { Self.cleanup(e) }
        let a = try Self.storeAHE(e, uid: e.s.uidA, channels: ["ch1", "ch2"])
        let saved = try Self.save(e, hits: [try Self.hit(e, datasetID: a.datasetIDs[0])])
        let plot = try publish(e, saved)
        #expect(try e.service.listPlots(rootURL: e.s.root)[0].record.liveState == "current")

        let state = try e.service.datasetCorrectionState(sourceID: a.sourceID, rootURL: e.s.root)
        let profile = try #require(state.profiles.first { $0.id == "ahe_ppms_resistivity" })
        let adapter = try #require(StandardizationAdapterRegistry.adapter(fileName: "AHE_10K.dat", confirmedWorkflowID: "ahe") as? any MeasurementTableLoadingAdapter)
        _ = try e.service.correctSourceAndReviseDataset(
            DatasetCorrectionRequest(
                sourceID: a.sourceID, datasetID: a.datasetIDs[0], sampleUID: state.sampleUID,
                expectedRevision: state.revision, expectedContextDigest: state.contextDigest,
                conditions: ["temperature": "20K"],
                effectiveChannels: [EffectiveChannel(id: "ch1"), EffectiveChannel(id: "ch2")],
                profileID: profile.id, profileHash: profile.contentHash, confirmsSignalSourceChange: true
            ),
            adapter: adapter, operationID: "rev", rootURL: e.s.root
        )
        #expect(try e.service.listPlots(rootURL: e.s.root)[0].record.liveState == "stale")
        // The captured revision-1 input can no longer be published.
        #expect(throws: LibraryAssetError.self) { _ = try publish(e, saved) }

        #expect(throws: LibraryAssetError.self) { _ = try e.service.planAssetDeletion(target: .dataset(a.datasetIDs[0]), rootURL: e.s.root) }
        #expect(throws: LibraryAssetError.self) { _ = try e.service.planAssetDeletion(target: .source(a.sourceID), rootURL: e.s.root) }
        let plotPlan = try e.service.planAssetDeletion(target: .plot(plot.plotID), rootURL: e.s.root)
        #expect(plotPlan.assetsToDelete == [plot.plotID] && plotPlan.retainedAssets == [a.datasetIDs[0]])
        _ = try e.service.commitAssetDeletion(target: .plot(plot.plotID), plan: plotPlan, operationID: "del-plot", rootURL: e.s.root)
        #expect(try e.service.listPlots(rootURL: e.s.root).isEmpty)
        // The data stays and can be analyzed again.
        #expect(try e.service.listMeasurementCatalog(rootURL: e.s.root).datasets.count == 1)
    }

    @MainActor
    @Test("A trashed Sample hides its Plot inputs from new saves")
    func trashedSampleRefusesSave() throws {
        let e = try Self.makeEnv(); defer { Self.cleanup(e) }
        let a = try Self.storeAHE(e, uid: e.s.uidA, channels: ["ch1"])
        let saved = try Self.save(e, hits: [try Self.hit(e, datasetID: a.datasetIDs[0])])
        _ = try e.s.store.moveSampleToTrash(sample: e.s.sampleA, rootURL: e.s.root)
        #expect(throws: LibraryAssetError.self) { _ = try publish(e, saved) }
        // The read seam refuses it as well: the Dataset is no longer listed for an active Sample.
        #expect(throws: LibraryAssetError.self) {
            _ = try e.service.resolveMeasurementInput(datasetID: a.datasetIDs[0], rootURL: e.s.root)
        }
    }

    @Test("The shipped AFM format and the registry keep their contract")
    func registry() {
        #expect(LibraryAssetService.supportedPlotFormats == [AFMPlotCodec.format, XYCurvesPlotCodec.format, RSMPlotCodec.format])
        #expect(PlotFormatRegistry.descriptor(for: AFMPlotCodec.format)?.workflowLabel == "AFM")
        #expect(PlotFormatRegistry.descriptor(for: RSMPlotCodec.format)?.workflowLabel == "RSM")
        #expect(PlotFormatRegistry.descriptor(for: "nope") == nil)
    }
}
