import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Task 11 P2b AC3/AC4: RT on standard Datasets — one semantic read for DAT and LVM, channel isolation,
/// refusals, and the formal Plot lifecycle. Isolated synthetic Libraries only.
@Suite("RT semantic workflow")
@MainActor
struct RTSemanticWorkflowTests {
    typealias P = P2a
    typealias F = RTFixtures

    struct Env {
        let base: P2a.Env
        let lease: LibraryWriteLease
        let lockDir: URL
    }

    private func makeEnv() throws -> Env {
        let base = try F.makeEnv()
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "rtlease_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: base.root) == .writable)
        base.service.writeLease = lease
        return Env(base: base, lease: lease, lockDir: lockDir)
    }

    private func cleanup(_ e: Env) {
        e.lease.release()
        try? FileManager.default.removeItem(at: e.lockDir)
        P.cleanup(e.base)
    }

    private func dataset(_ e: Env, name: String, bytes: Data, channels: [String]?) throws -> String {
        let source = try P.ingest(e.base, name: name, bytes: bytes, channels: channels)
        return try #require(try P.standardize(e.base, source, name: name).datasetIDs.first)
    }

    /// A PPMS file whose ch1 and ch3 measured two devices: one Dataset each, in that order.
    private func twoChannelDatasets(_ e: Env) throws -> [String] {
        let source = try RTPerChannelTests().ingest(
            e.base, [EffectiveChannel(id: "ch1", device: "30deg"), EffectiveChannel(id: "ch3", device: "60deg")]
        )
        let ids = try P.standardize(e.base, source, name: "two_RT.dat").datasetIDs
        #expect(ids.count == 2)
        return ids
    }

    private func correct(
        _ e: Env, _ datasetID: String, conditions: [String: String] = [:], channel: String? = nil, operationID: String
    ) throws {
        let sourceID = try #require(try e.base.service.listMeasurementCatalog(rootURL: e.base.root).datasets.first { $0.datasetID == datasetID }).sourceID
        let state = try e.base.service.datasetCorrectionState(sourceID: sourceID, datasetID: datasetID, rootURL: e.base.root)
        let profile = try #require(state.profiles.first { $0.id == "rt_ppms_resistivity" })
        _ = try e.base.service.correctSourceAndReviseDataset(
            DatasetCorrectionRequest(
                sourceID: sourceID, datasetID: datasetID, sampleUID: state.sampleUID, expectedRevision: state.revision,
                expectedContextDigest: state.contextDigest, conditions: conditions,
                effectiveChannels: channel.map { [EffectiveChannel(id: $0)] },
                profileID: profile.id, profileHash: profile.contentHash, confirmsSignalSourceChange: true
            ),
            adapter: try #require(P.adapter(for: "two_RT.dat") as? any MeasurementTableLoadingAdapter),
            operationID: operationID, rootURL: e.base.root
        )
    }

    private func hit(_ e: Env, _ datasetID: String) throws -> WorkflowMeasurementSearchHit {
        let hits = try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: e.base.root, textTokens: [], numericTerms: [], displayNameByID: [:]
        )
        return try #require(hits.first { $0.id == datasetID })
    }

    private func analyze(_ e: Env, _ hit: WorkflowMeasurementSearchHit) -> [RTAnalysisResult] {
        AnalyzeRTWorkflowUseCase().executeStandard(
            hit: hit, workflowID: "rt", resolve: AnalyzeRTWorkflowUseCase.libraryResolver(rootPath: e.base.root.path)
        )
    }

    private func run(_ store: RTWorkspaceStore, _ hits: [WorkflowMeasurementSearchHit]) async throws {
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot( selectedHits: hits
        ))
        for _ in 0..<500 where store.isAnalyzing || store.isDisplayRendering { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!store.isAnalyzing)
    }

    @Test("DAT (current reversal) and LVM (1ω) give the same sorted Rxx(T) through one semantic read, without the path")
    func datAndLVM() throws {
        let e = try makeEnv(); defer { cleanup(e) }
        let dat = try dataset(e, name: "ch2_smp_RT.dat", bytes: F.ppms(), channels: ["ch2"])
        let lvm = try dataset(e, name: "smp_RT.lvm", bytes: F.lvm(), channels: nil)
        let a = analyze(e, try hit(e, dat)), b = analyze(e, try hit(e, lvm))
        #expect(a.count == 1 && b.count == 1)
        #expect(a[0].temperatureK == [10, 150, 300] && a[0].rxx == [45.25, 80, 120.5])
        #expect(b[0].temperatureK == a[0].temperatureK && b[0].rxx == a[0].rxx)
        #expect(a[0].standardInput?.harmonic == "dc" && b[0].standardInput?.harmonic == "1ω")
        #expect(a[0].channelID == "ch2" && b[0].channelID == "file")
        #expect(a[0].sourceFilePath == dat && a[0].standardInput?.sampleUID == e.base.s.uidA)
    }

    @Test("A standard RT file counts in the RT column of the Workbench overview, whatever the stored spelling")
    func overviewColumn() async throws {
        let e = try makeEnv(); defer { cleanup(e) }
        let id = try dataset(e, name: "ch2_smp_RT.dat", bytes: F.ppms(), channels: ["ch2"])
        let second = try dataset(e, name: "smp_RT.lvm", bytes: F.lvm(), channels: nil)
        let summaries = try await BuildSampleWorkSummariesUseCase(linkedDatasetIDs: { [] }).execute(.init(
            hits: [try hit(e, id), try hit(e, second)], workflowColumns: [.init(id: WorkflowKey.rt.rawValue, displayName: "RT")]
        ))
        #expect(summaries.first?.unknownWorkflowIDs == [])
        #expect(summaries.first?.workflowRows.first?.fileCount == 2)
    }

    @Test("Each confirmed bridge is its own curve; no channel, a foreign channel, an unmapped file or a path read nothing")
    func channelsAndRefusals() throws {
        let e = try makeEnv(); defer { cleanup(e) }
        let two = try twoChannelDatasets(e)
        var selected = try hit(e, two[0])
        let results = try two.flatMap { analyze(e, try hit(e, $0)) }
        #expect(results.map(\.channelID) == ["ch1", "ch3"] && results[1].rxx == [8, 9, 7])
        #expect(results.map(\.device) == ["30deg", "60deg"])
        let payload = try #require(RTPlotRenderer().makePayloads(results: results)?.manifestPayload)
        #expect(Set(payload.series.compactMap { $0.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey] }).count == 2)

        selected.channels = ["ch2"]
        #expect(analyze(e, selected).allSatisfy { $0.rxx.isEmpty && !$0.warnings.isEmpty })
        selected.channels = []
        #expect(analyze(e, selected).allSatisfy { $0.rxx.isEmpty && !$0.warnings.isEmpty })
        // The path entry never reads a standard hit.
        #expect(AnalyzeRTWorkflowUseCase().execute(hit: try hit(e, two[0]), workflowID: "rt").rxx.isEmpty)
    }

    @Test("A Dataset without a mapping snapshot is refused with the next step, never read by column position")
    func unmapped() throws {
        let base = try F.makeEnv(enabled: []); defer { P.cleanup(base) }
        let e = Env(base: base, lease: LibraryWriteLease(lockDirectory: base.root), lockDir: base.root)
        let id = try dataset(e, name: "ch2_smp_RT.dat", bytes: F.ppms(), channels: ["ch2"])
        let results = analyze(e, try hit(e, id))
        #expect(results.allSatisfy { $0.rxx.isEmpty })
        #expect(results.first?.warnings.first?.contains("Correct Data") == true)
    }

    @Test("Analyze, save a formal Plot, reopen it from the Library and export from the stored curves")
    func formalPlot() async throws {
        let e = try makeEnv(); defer { cleanup(e) }
        let two = try twoChannelDatasets(e)
        let lvm = try dataset(e, name: "smp_RT.lvm", bytes: F.lvm(), channels: nil)
        let store = RTWorkspaceStore(workflowID: "rt")
        store.lastLibraryRootPath = e.base.root.path
        try await run(store, try two.map { try hit(e, $0) } + [try hit(e, lvm)])
        let capture = try #require(store.analysisCapture)
        #expect(capture.inputs.count == 3 && capture.bindings.count == 3 && !store.packSupported)
        #expect(store.formalPlotUnavailableReason(currentRootURL: e.base.root) == nil)

        store.saveFormalPlot(mode: .new, currentRootURL: e.base.root, service: e.base.service)
        for _ in 0..<500 where store.isSavingFormalPlot { try await Task.sleep(for: .milliseconds(10)) }
        let row = try #require(try e.base.service.listPlots(rootURL: e.base.root).first, "\(store.saveMessage ?? "")")
        #expect(row.record.format == XYCurvesPlotCodec.format && row.inputs.count == 3 && row.record.liveState == "current")

        // The two channels of the same raw file and the LVM input are three distinct plotted Datasets.
        let persistence = LocalPersistenceStub(archivedRecords: [], projects: [])
        let workbench = WorkbenchFeatureStore(libraryRepository: LibraryRepository(persistence: persistence))
        workbench.workflowDefinitions = [WorkflowDefinition(id: WorkflowKey.rt.rawValue, displayName: "RT", conditionFields: [])]
        workbench.trackerLibrarySettings.rootPath = e.base.root.path
        let tracker = workbench.sampleWorkTracker
        tracker.refresh()
        await tracker.refreshTask?.value
        #expect(tracker.lastErrorMessage == nil)
        let progress = try #require(tracker.summaries.first?.workflowRows.first)
        #expect(progress.fileCount == 3 && progress.chartLinkedFileCount == 3 && progress.status == .hasChart)

        let summary = try #require(try FormalPlotLibrary(service: e.base.service).summaries(rootURL: e.base.root).first)
        #expect(summary.workflowLabel == "RT")
        let stored = try XYCurvesPlotCodec.decode(files: try e.base.service.loadPlot(plotID: row.record.id, rootURL: e.base.root).files)
        #expect(stored.manifest.workflowID == "rt" && stored.manifest.science.fieldUnit == nil)
        let output = try XYCurvesPlotCodec.render(stored: stored, styleDefaults: [:])
        #expect(!output.pdfData.isEmpty && !output.imageData.isEmpty)

        let reopened = RTWorkspaceStore(workflowID: "rt")
        let target = try #require(store.openedFormalPlot)
        reopened.prepareToOpenFormalPlot(manifest: stored.manifest, target: target, libraryRootPath: e.base.root.path)
        try await run(reopened, try two.map { try hit(e, $0) } + [try hit(e, lvm)])
        #expect(reopened.openedFormalPlot?.plotID == row.record.id)
        let again = try #require(reopened.tabs.activeManifestPayload)
        #expect(again.series.map(\.y) == stored.series.map(\.y))

        // Different data ends the replace target.
        try await run(reopened, [try hit(e, lvm)])
        #expect(reopened.openedFormalPlot == nil)

        // Correcting the data later marks the Live Plot stale and leaves its curves alone.
        try correct(e, two[1], channel: "ch2", operationID: "rt-fix")
        #expect(try e.base.service.listPlots(rootURL: e.base.root)[0].record.liveState == "stale")
        let kept = try XYCurvesPlotCodec.decode(files: try e.base.service.loadPlot(plotID: row.record.id, rootURL: e.base.root).files)
        #expect(kept.series.map(\.y) == stored.series.map(\.y))
    }

    @Test("A search hit older than a correction: values, conditions, legend and title all come from the current revision")
    func correctedAfterSearch() async throws {
        let e = try makeEnv(); defer { cleanup(e) }
        let id = try dataset(e, name: "two_RT.dat", bytes: F.ppms(), channels: ["ch1"])
        let old = try hit(e, id)
        let revision = try P.resolve(e.base, id).identity.revision
        try correct(e, id, conditions: ["temperature": "77K", "device": "devB"], operationID: "rt-late-fix")

        let results = analyze(e, old)
        #expect(results.map(\.channelID) == ["ch1"])
        #expect(results[0].standardInput?.revision == revision + 1)
        #expect(results[0].conditions["temperature"] == "77K" && results[0].device == "devB")
        #expect(results[0].sampleMetadata?["temperature"] == "77K" && results[0].sampleMetadata?["device"] == "devB")
        #expect(results[0].warnings.contains { $0.contains("Search again") })
        // An up-to-date hit carries no such notice.
        #expect(analyze(e, try hit(e, id)).allSatisfy { $0.warnings.isEmpty })

        let store = RTWorkspaceStore(workflowID: "rt")
        store.lastLibraryRootPath = e.base.root.path
        try await run(store, [old])
        #expect(store._titleTokens["测试温度"] == "77K")

        // A channel that is no longer confirmed is refused, not replaced by the new one.
        try correct(e, id, channel: "ch2", operationID: "rt-channel-fix")
        let moved = analyze(e, old)
        #expect(moved.allSatisfy { $0.rxx.isEmpty && $0.conditions.isEmpty && !$0.warnings.isEmpty })
    }

    @Test("A failed redraw ends the busy state, says why and blocks saving only until a redraw succeeds")
    func failedRedraw() async throws {
        let e = try makeEnv(); defer { cleanup(e) }
        let id = try dataset(e, name: "ch2_smp_RT.dat", bytes: F.ppms(), channels: ["ch2"])
        let store = RTWorkspaceStore(workflowID: "rt")
        store.lastLibraryRootPath = e.base.root.path
        try await run(store, [try hit(e, id)])
        func redraw() async throws {
            store.rerenderForStyleChange()
            for _ in 0..<500 where store.isDisplayRendering { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!store.isDisplayRendering)
        }

        struct Boom: Error {}
        let working = store.displayRender
        store.displayRender = { _ in throw Boom() }
        store.saveMessage = "Saved a new plot to the Library."
        try await redraw()
        // The result area shows `saveMessage ?? analysisMessage`: an earlier save must not hide the failure.
        #expect(store.isFigureOutOfDate && store.saveMessage == nil)
        #expect(store.analysisMessage?.contains("could not be redrawn") == true)
        #expect(store.formalPlotUnavailableReason(currentRootURL: e.base.root)?
            .contains("could not be redrawn") == true)

        store.displayRender = working
        try await redraw()
        #expect(!store.isFigureOutOfDate && store.analysisMessage == nil)
        #expect(store.formalPlotUnavailableReason(currentRootURL: e.base.root) == nil)
    }

    @Test("A standard run that reads nothing leaves no figure and nothing to save")
    func failedRunKeepsNoFigure() async throws {
        let e = try makeEnv(); defer { cleanup(e) }
        let id = try dataset(e, name: "ch2_smp_RT.dat", bytes: F.ppms(), channels: ["ch2"])
        var selected = try hit(e, id)
        let store = RTWorkspaceStore(workflowID: "rt")
        store.lastLibraryRootPath = e.base.root.path
        try await run(store, [selected])
        #expect(store.tabs.activeImageData != nil && store.analysisCapture != nil)
        selected.channels = []
        try await run(store, [selected])
        #expect(store.tabs.activeImageData == nil && store.analysisCapture == nil)
        #expect(store.analysisMessage?.contains("channel") == true)
    }
}

/// Task 11 P2b B: what the manual entry points offer after a mapping refusal.
@Suite("RT manual mapping entry")
struct RTManualMappingTests {
    typealias P = P2a
    typealias F = RTFixtures

    @Test("Only applicable mappings are offered; a chosen one standardizes; a channel supplement clears the refusal")
    func chooseAndSupplement() throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        var book = try F.defaultBookText()
        // A second, synthetic profile on the same layout makes the choice ambiguous.
        let json = try #require(try JSONSerialization.jsonObject(with: Data(book.utf8)) as? [String: Any])
        var profiles = try #require(json["profiles"] as? [[String: Any]])
        var copy = try #require(profiles.first { $0["id"] as? String == "rt_ppms_resistivity" })
        copy["id"] = "rt_ppms_second"
        profiles.append(copy)
        var changed = json
        changed["profiles"] = profiles
        book = String(decoding: try JSONSerialization.data(withJSONObject: changed), as: UTF8.self)
        try P.writeBook(e, book)

        let source = try P.ingest(e, name: "ch2_smp_RT.dat", bytes: F.ppms(), channels: nil)
        let adapter = try #require(P.adapter(for: "ch2_smp_RT.dat") as? any MeasurementTableLoadingAdapter)
        func code(_ result: StandardizationResult) -> String? {
            if case let .notStandardized(code, _) = result { return code }
            return nil
        }
        let first = try P.standardize(e, source, name: "ch2_smp_RT.dat")
        #expect(code(first) == "mapping_conflict")
        let offered = try e.service.applicableMappingProfiles(sourceID: source, adapter: adapter, rootURL: e.root)
        #expect(Set(offered.map(\.id)) == ["rt_ppms_resistivity", "rt_ppms_second"])

        let unconfirmed = try e.service.standardizeSource(
            sourceID: source, adapter: adapter, operationID: "pick-1", rootURL: e.root, mappingProfileID: "rt_ppms_resistivity"
        )
        #expect(code(unconfirmed) == "channel_unconfirmed")
        #expect(StandardizationRefusalText.nextStep("channel_unconfirmed")?.contains("Fill in missing info") == true)
        _ = try e.service.amendSourceContext(
            sourceID: source, operationID: "channels", changes: SourceContextAmendment(effectiveChannels: [EffectiveChannel(id: "ch2")]),
            rootURL: e.root
        )
        let wrong = try e.service.standardizeSource(
            sourceID: source, adapter: adapter, operationID: "pick-2", rootURL: e.root, mappingProfileID: "rt_zurich_lvm"
        )
        #expect(code(wrong) == "mapping_incompatible")
        let done = try e.service.standardizeSource(
            sourceID: source, adapter: adapter, operationID: "pick-3", rootURL: e.root, mappingProfileID: "rt_ppms_second"
        )
        #expect(done.datasetIDs.count == 1)
        #expect(!StandardizationRefusalText.isMappingRefusal("no_adapter"))
    }
}
