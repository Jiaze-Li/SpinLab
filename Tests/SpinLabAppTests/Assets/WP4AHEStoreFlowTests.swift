import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// WP4: the AHE Workbench store on standard Datasets — run, formal save, replace, reopen, display versus
/// science changes, and Sample Result offers. Isolated synthetic Library; no GUI.
@Suite("WP4 AHE Workbench store flow")
struct WP4AHEStoreFlowTests {
    typealias W = WP3CatalogTests
    typealias E = WP4AHEClosedLoopTests

    @MainActor
    private func analyze(_ store: AHEWorkspaceStore, _ hits: [WorkflowMeasurementSearchHit]) async {
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            workflowID: "ahe", queryText: "", selectedIDs: Set(hits.map(\.id)), selectedHits: hits,
            sourceHitCount: hits.count, selectionSource: .canonicalSnapshot
        ))
        await settle(store)
    }

    @MainActor
    private func settle(_ store: AHEWorkspaceStore) async {
        for _ in 0..<800 where store.isPlotRendering || store.isDisplayRendering || store.isSavingFormalPlot {
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .milliseconds(60))
        for _ in 0..<400 where store.isPlotRendering || store.isDisplayRendering || store.isSavingFormalPlot {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    private func save(_ store: AHEWorkspaceStore, _ e: E.Env, _ mode: FormalPlotSaveMode) async {
        store.saveFormalPlot(mode: mode, currentRootURL: e.s.root, service: e.service, onComplete: nil)
        await settle(store)
    }

    @MainActor
    @Test("Analyze → New Plot → Replace → reopen with the display state kept → Result offer bound to the Dataset")
    func fullFlow() async throws {
        let e = try E.makeEnv(); defer { E.cleanup(e) }
        let stored = try E.storeAHE(e, uid: e.s.uidA, channels: ["ch1", "ch2"])
        let hit = try E.hit(e, datasetID: stored.datasetIDs[0])
        let store = AHEWorkspaceStore(workflowID: "ahe")
        store.lastLibraryRootPath = e.s.root.path
        store.librarySessionProvider = { "session-1" }
        #expect(store.formalPlotUnavailableReason(currentRootURL: e.s.root, isV2Library: true) != nil)
        #expect(!store.usesFormalPlotSave(isV2Library: true), "nothing analyzed: the legacy controls stay")

        await analyze(store, [hit])
        let capture = try #require(store.analysisCapture)
        #expect(Set(capture.inputs.map(\.channelID)) == ["ch1", "ch2"] && capture.inputs.allSatisfy { $0.datasetID == stored.datasetIDs[0] && $0.revision == 1 })
        #expect(store.usesFormalPlotSave(isV2Library: true) && !store.usesFormalPlotSave(isV2Library: false))
        #expect(!store.packSupported)
        #expect(store.formalPlotUnavailableReason(currentRootURL: e.s.root, isV2Library: true) == nil)
        #expect(store.formalPlotUnavailableReason(currentRootURL: e.s.root, isV2Library: false) != nil)

        // Result offer: bound to the Sample UID, Dataset and revision, never to a path.
        let offer = store.resultOffer(sampleKey: hit.sampleKey, metric: .hc)
        // Two channels → two curves for one Sample → ambiguous, so no candidate (existing Task 12 rule).
        #expect(offer.candidates.isEmpty && offer.unavailableReason?.contains("2 curves") == true)

        await save(store, e, .new)
        let lib = FormalPlotLibrary(service: e.service)
        var list = try lib.summaries(rootURL: e.s.root)
        #expect(list.count == 1 && store.saveMessage == "Saved a new plot to the Library.")
        let first = list[0]
        #expect(first.workflowLabel == "AHE" && first.inputSet?.count == 2 && first.sampleUIDs == [e.s.uidA])
        #expect(store.openedFormalPlot?.plotID == first.plotID)
        let subject = try #require(store.formalPlotSaveSubject)
        #expect(FormalPlotRanker.recommend(list, subject: subject) == .replace(plotID: first.plotID))

        // A display-only edit redraws without re-reading; saving is refused only while the redraw is in flight.
        store.updatePlotTitle("Edited title")
        #expect(store.isDisplayRendering && store.formalPlotUnavailableReason(currentRootURL: e.s.root, isV2Library: true) != nil)
        await settle(store)
        #expect(!store.isDisplayRendering)
        await save(store, e, .replace(.init(plotID: first.plotID, expectedRevision: 1, expectedInputs: first.inputs)))
        list = try lib.summaries(rootURL: e.s.root)
        #expect(list.count == 1 && list[0].revision == 2 && list[0].title == "Edited title")
        #expect(store.openedFormalPlot?.expectedRevision == 2)

        // Reopen in a fresh store: the typed title and the science setting survive the re-analysis.
        let loaded = try e.service.loadPlot(plotID: first.plotID, rootURL: e.s.root)
        let manifest = try XYCurvesPlotCodec.decode(files: loaded.files).manifest
        #expect(manifest.display.titleOverride == "Edited title" && manifest.science.methodID == "ahe_ordinary_hall_linear_v1")
        let reopened = AHEWorkspaceStore(workflowID: "ahe")
        reopened.prepareToOpenFormalPlot(
            manifest: manifest,
            target: FormalPlotReplaceTarget(plotID: first.plotID, expectedRevision: loaded.row.record.currentRevision, expectedInputs: loaded.row.inputs),
            libraryRootPath: e.s.root.path
        )
        await analyze(reopened, [hit])
        #expect(reopened.tabs.activeState.titleOverride == "Edited title")
        #expect(reopened.openedFormalPlot?.plotID == first.plotID)
        #expect(reopened.formalPlotSaveSubject?.openedPlotID == first.plotID)

        // A stale target is refused and New Plot is offered; nothing is written.
        await save(reopened, e, .replace(.init(plotID: first.plotID, expectedRevision: 1, expectedInputs: first.inputs)))
        #expect(reopened.saveMessage?.contains("New Plot") == true)
        #expect(try lib.summaries(rootURL: e.s.root).first?.revision == 2)
    }

    @MainActor
    @Test("One curve per Sample offers Hc and R_AHE bound to the Sample UID, Dataset and revision; another Sample's Dataset drops the open target")
    func resultOfferAndTargetDrop() async throws {
        let e = try E.makeEnv(); defer { E.cleanup(e) }
        let a = try E.storeAHE(e, uid: e.s.uidA, channels: ["ch1"])
        let b = try E.storeAHE(e, uid: e.s.uidB, channels: ["ch2"], conditions: ["temperature": "20K"])
        let hitA = try E.hit(e, datasetID: a.datasetIDs[0]), hitB = try E.hit(e, datasetID: b.datasetIDs[0])
        let store = AHEWorkspaceStore(workflowID: "ahe")
        store.lastLibraryRootPath = e.s.root.path
        store.librarySessionProvider = { "session-1" }
        await analyze(store, [hitA])
        let offer = store.resultOffer(sampleKey: hitA.sampleKey, metric: .hc)
        let candidate = try #require(offer.candidates.first)
        #expect(candidate.sourceSampleUID == e.s.uidA && candidate.sourceDatasetID == a.datasetIDs[0] && candidate.sourceDatasetRevision == 1)
        #expect(candidate.conditions == ["temperature": "10K"] && candidate.inputSummary.hasSuffix("ch1"))

        await save(store, e, .new)
        #expect(store.openedFormalPlot != nil)
        await analyze(store, [hitB])
        #expect(store.openedFormalPlot == nil, "other data ends the explicit replace target")
        #expect(store.analysisCapture?.inputs.first?.datasetID == b.datasetIDs[0])
    }

    @MainActor
    @Test("Outdated search hit conditions do not leak into plot title, lastRenderedConditionsBySampleKey, or style rerenders")
    func liveConditionsWinOverStaleSearchHitAcrossTitleAndRerender() async throws {
        let e = try E.makeEnv(); defer { E.cleanup(e) }
        let a = try E.storeAHE(e, uid: e.s.uidA, channels: ["ch1"], conditions: ["temperature": "10K"])
        let staleHit = try E.hit(e, datasetID: a.datasetIDs[0])
        #expect(staleHit.conditions["temperature"] == "10K")

        // Correct Dataset temperature from 10K -> 77K while keeping the stale search hit.
        let state = try e.service.datasetCorrectionState(sourceID: a.sourceID, rootURL: e.s.root)
        let profile = try #require(state.profiles.first { $0.id == "ahe_ppms_resistivity" })
        let adapter = try #require(StandardizationAdapterRegistry.adapter(fileName: "AHE_10K.dat", confirmedWorkflowID: "ahe") as? any MeasurementTableLoadingAdapter)
        _ = try e.service.correctSourceAndReviseDataset(
            DatasetCorrectionRequest(
                sourceID: a.sourceID, datasetID: a.datasetIDs[0], sampleUID: state.sampleUID,
                expectedRevision: state.revision, expectedContextDigest: state.contextDigest,
                conditions: ["temperature": "77K"],
                effectiveChannels: [EffectiveChannel(id: "ch1")],
                profileID: profile.id, profileHash: profile.contentHash, confirmsSignalSourceChange: true
            ),
            adapter: adapter, operationID: "temp-fix", rootURL: e.s.root
        )

        let store = AHEWorkspaceStore(workflowID: "ahe")
        store.lastLibraryRootPath = e.s.root.path
        store.librarySessionProvider = { "session-1" }
        store.titleTemplate = "#tab #测试温度 #sample"
        store.cachedSearchResults = [staleHit]

        await analyze(store, [staleHit])
        #expect(store.lastRenderedConditionsBySampleKey[staleHit.sampleKey]?["temperature"] == "77K")
        #expect(store.titleDataTokens["测试温度"] == "77K")
        #expect(store.tabs.activeManifestPayload?.title.contains("77K") == true)
        #expect(store.tabs.activeManifestPayload?.title.contains("10K") == false)

        // Style redraw must preserve the live 77K condition snapshot, never revert to staleHit's 10K.
        store.rerenderForStyleChange()
        await settle(store)
        #expect(store.tabs.activeManifestPayload?.title.contains("77K") == true)
        #expect(store.tabs.activeManifestPayload?.title.contains("10K") == false)
    }

    @MainActor
    @Test("When Sample A fails and Sample B succeeds, lastRenderedSampleKeys, conditions, title, and style rerender only include Sample B")
    func crossSampleFailureExcludesFailedSampleFromSnapshotAndRerender() async throws {
        let e = try E.makeEnv(); defer { E.cleanup(e) }
        // Sample A: unmapped codec v1 dataset at 10K (fails semantic ingestion).
        e.base.service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: [], loadBook: { .failed(code: "mapping_book_unavailable", detail: "none") }, filenameRules: { nil }
        )
        let failedA = try W.store(e.base, uid: e.s.uidA, name: "failed_A_10K.dat", channels: ["ch1"], conditions: ["temperature": "10K"])
        // Sample B: valid mapped codec v2 dataset at 77K.
        let bookDir = e.bookDir
        e.base.service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: ["RT", "AHE"],
            loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: bookDir) },
            filenameRules: { FilenameRuleSet.empty() }
        )
        let okB = try E.storeAHE(e, uid: e.s.uidB, name: "ok_B_77K.dat", channels: ["ch1"], conditions: ["temperature": "77K"])

        let hitA = try E.hit(e, datasetID: failedA.datasetIDs[0])
        let hitB = try E.hit(e, datasetID: okB.datasetIDs[0])

        let store = AHEWorkspaceStore(workflowID: "ahe")
        store.lastLibraryRootPath = e.s.root.path
        store.librarySessionProvider = { "session-1" }
        store.titleTemplate = "#tab #测试温度 #sample"
        store.cachedSearchResults = [hitA, hitB]

        await analyze(store, [hitA, hitB])
        #expect(store.lastRenderedSampleKeys == [hitB.sampleKey])
        #expect(store.lastRenderedConditionsBySampleKey[hitA.sampleKey] == nil)
        #expect(store.lastRenderedConditionsBySampleKey[hitB.sampleKey]?["temperature"] == "77K")
        #expect(store.titleDataTokens["测试温度"] == "77K")
        #expect(store.titleDataTokens["sample"] == hitB.sampleBatchAndSubstrate)
        #expect(store.tabs.activeManifestPayload?.title.contains("77K") == true)
        #expect(store.tabs.activeManifestPayload?.title.contains("10K") == false)
        #expect(store.tabs.activeManifestPayload?.title.contains(hitB.sampleBatchAndSubstrate) == true)

        // Style rerender must consume only the saved snapshot and never fall back to hitA in cachedSearchResults.
        store.rerenderForStyleChange()
        await settle(store)
        #expect(store.tabs.activeManifestPayload?.title.contains("77K") == true)
        #expect(store.tabs.activeManifestPayload?.title.contains("10K") == false)
        #expect(store.tabs.activeManifestPayload?.title.contains(hitB.sampleBatchAndSubstrate) == true)
    }

    @MainActor
    @Test("When first selection for a Sample fails and second succeeds, condition snapshot and title use the surviving curve")
    func failedFirstSelectionDoesNotPoisonConditionSnapshotOrTitle() async throws {
        let e = try E.makeEnv(); defer { E.cleanup(e) }
        // First: unmapped codec v1 dataset at 10K (will fail semantic ingestion).
        e.base.service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: [], loadBook: { .failed(code: "mapping_book_unavailable", detail: "none") }, filenameRules: { nil }
        )
        let failed = try W.store(e.base, uid: e.s.uidA, name: "failed_10K.dat", channels: ["ch1"], conditions: ["temperature": "10K"])
        // Second: valid mapped codec v2 dataset at 77K for the same Sample.
        let bookDir = e.bookDir
        e.base.service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: ["RT", "AHE"],
            loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: bookDir) },
            filenameRules: { FilenameRuleSet.empty() }
        )
        let ok = try E.storeAHE(e, uid: e.s.uidA, name: "ok_77K.dat", channels: ["ch1"], conditions: ["temperature": "77K"])

        let failedHit = try E.hit(e, datasetID: failed.datasetIDs[0])
        let okHit = try E.hit(e, datasetID: ok.datasetIDs[0])

        let store = AHEWorkspaceStore(workflowID: "ahe")
        store.lastLibraryRootPath = e.s.root.path
        store.librarySessionProvider = { "session-1" }
        store.titleTemplate = "#tab #测试温度 #sample"
        store.cachedSearchResults = [failedHit, okHit]

        await analyze(store, [failedHit, okHit])
        #expect(store.lastRenderedConditionsBySampleKey[okHit.sampleKey]?["temperature"] == "77K")
        #expect(store.titleDataTokens["测试温度"] == "77K")
        #expect(store.tabs.activeManifestPayload?.title.contains("77K") == true)
        #expect(store.tabs.activeManifestPayload?.title.contains("10K") == false)

        store.rerenderForStyleChange()
        await settle(store)
        #expect(store.tabs.activeManifestPayload?.title.contains("77K") == true)
        #expect(store.tabs.activeManifestPayload?.title.contains("10K") == false)
    }

    @MainActor
    @Test("A Sample without confirmed channels is skipped with an explanation; it never defaults to ch1")
    func unconfirmedChannelsSkipped() async throws {
        let e = try E.makeEnv(); defer { E.cleanup(e) }
        e.base.service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: [], loadBook: { .failed(code: "mapping_book_unavailable", detail: "none") }, filenameRules: { nil }
        )
        let u = try W.store(e.base, uid: e.s.uidA, channels: nil)
        let hit = try E.hit(e, datasetID: u.datasetIDs[0])
        let store = AHEWorkspaceStore(workflowID: "ahe")
        store.lastLibraryRootPath = e.s.root.path
        await analyze(store, [hit])
        #expect(store.analysisCapture == nil && store.plotMessage?.contains("no channel is confirmed") == true)
        #expect(store.formalPlotUnavailableReason(currentRootURL: e.s.root, isV2Library: true) != nil)
    }
}
