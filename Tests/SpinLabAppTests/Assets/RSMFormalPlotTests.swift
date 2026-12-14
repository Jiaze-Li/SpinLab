import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Closed-loop and store tests for #502: RSM formal Plot saving, PDF redraw, and reopen.
@Suite("RSM formal Plot saving (#502)")
struct RSMFormalPlotTests {
    private static let sampleRSM = """
    # synthetic RSM HL scan (K = 0 fixed)
    H     K     L     Detector
    -1.0  0.0   1.0   100.0
     0.0  0.0   1.0   200.0
    -1.0  0.0   2.0   150.0
     0.0  0.0   2.0   300.0
    """

    @Test("RSMPlotCodec round-trips grid and manifest, rejects tampered matrix, and redraws PDF without Dataset")
    func codecRoundTripAndPDFRedraw() throws {
        let measurement = try RSMTextLoader.parseMeasurement(text: Self.sampleRSM, sourceFilePath: "scan_hl.txt")
        var display = HeatmapTabRenderState()
        display.zLabelOverride = "Counts (a.u.)"
        let candidate = try RSMPlotComputation.run(
            measurement: measurement,
            title: "PN100 · HL",
            sourceRef: "dst_rsm_1",
            requestedView: .hl,
            adaptView: true,
            display: .init(displayState: display)
        )
        let input = PlotInputRef(datasetID: "dst_rsm_1", channelID: measurementFileChannelID, revision: 1)
        let encoded = try RSMPlotCodec.encode(
            candidate: candidate, input: input, sampleUIDs: ["smp_a"], title: "PN100 · HL",
            displayState: display, warnings: ["sample warning"], savedAt: Date(timeIntervalSince1970: 1_700_000_000),
            appVersion: "test"
        )
        #expect(encoded.format == RSMPlotCodec.format)

        let files = Dictionary(uniqueKeysWithValues: encoded.files.map { ($0.name, $0.data) })
        let decoded = try RSMPlotCodec.decode(files: files)
        #expect(decoded.manifest.view == RSMView.hl.rawValue)
        #expect(decoded.manifest.zLabel == "Counts (a.u.)")
        #expect(decoded.manifest.nX == 2)
        #expect(decoded.manifest.nY == 2)
        #expect(decoded.manifest.warnings == ["sample warning"])
        #expect(decoded.zMatrix == candidate.payload.grid.zMatrix)

        let redrawn = try RSMPlotCodec.render(stored: decoded, styleDefaults: [:])
        #expect(!redrawn.pdfData.isEmpty)
        #expect(String(decoding: redrawn.pdfData.prefix(4), as: UTF8.self) == "%PDF")

        // Corrupting the matrix bytes must fail the SHA-256 integrity check.
        var tampered = files
        var badMatrix = try #require(tampered[RSMPlotCodec.matrixName])
        badMatrix[0] ^= 0xFF
        tampered[RSMPlotCodec.matrixName] = badMatrix
        #expect(throws: RSMPlotCodec.CodecError.matrixMismatch) {
            _ = try RSMPlotCodec.decode(files: tampered)
        }
    }

    @Test("LibraryAssetService publishes and lists an RSM formal Plot from a whole-file V2 Dataset, rejecting non-file channel")
    func servicePublishAndChannelValidation() throws {
        let env = try WP3CatalogTests.makeEnv()
        let lockDir = try Self.holdWriteLease(env)
        defer {
            env.service.writeLease.release()
            try? FileManager.default.removeItem(at: env.s.root)
            try? FileManager.default.removeItem(at: lockDir)
        }

        let stored = try WP3CatalogTests.store(
            env, uid: env.s.uidA, name: "scan_hl.txt",
            bytes: Data(Self.sampleRSM.utf8), workflow: "rsm", channels: nil, conditions: [:]
        )
        let measurement = try RSMTextLoader.parseMeasurement(text: Self.sampleRSM, sourceFilePath: "scan_hl.txt")
        let candidate = try RSMPlotComputation.run(
            measurement: measurement, title: "HL Scan", sourceRef: stored.datasetIDs[0],
            requestedView: .hl, adaptView: true, display: .init(displayState: .init())
        )
        let input = PlotInputRef(datasetID: stored.datasetIDs[0], channelID: measurementFileChannelID, revision: 1)
        let content = try RSMPlotCodec.encode(
            candidate: candidate, input: input, sampleUIDs: [env.s.uidA], title: "HL Scan",
            displayState: .init(), warnings: [], savedAt: Date(), appVersion: "test"
        )

        let result = try env.service.publishPlot(
            content: content, inputs: [input], operationID: "op-rsm-pub-1",
            capturedRootURL: env.s.root, rootURL: env.s.root
        )
        #expect(result.revision == 1)

        let summaries = try FormalPlotLibrary(service: env.service).summaries(rootURL: env.s.root)
        #expect(summaries.count == 1)
        let summary = try #require(summaries.first)
        #expect(summary.plotID == result.plotID)
        #expect(summary.workflowLabel == "RSM")
        #expect(summary.channelSummary == "HL")
        #expect(summary.inputSet == [PlotInputKey(datasetID: input.datasetID, channelID: input.channelID)])

        let wrongChannel = PlotInputRef(datasetID: stored.datasetIDs[0], channelID: "ch1", revision: 1)
        #expect(throws: LibraryAssetError.self) {
            _ = try env.service.publishPlot(
                content: content, inputs: [wrongChannel], operationID: "op-rsm-pub-bad",
                capturedRootURL: env.s.root, rootURL: env.s.root
            )
        }
    }

    @MainActor
    @Test("RSMWorkspaceStore saves New Plot, replaces it, and restores settings on prepareToOpenFormalPlot")
    func storeNewReplaceAndReopenFlow() async throws {
        let env = try WP3CatalogTests.makeEnv()
        let lockDir = try Self.holdWriteLease(env)
        defer {
            env.service.writeLease.release()
            try? FileManager.default.removeItem(at: env.s.root)
            try? FileManager.default.removeItem(at: lockDir)
        }

        let stored = try WP3CatalogTests.store(
            env, uid: env.s.uidA, name: "scan_hl.txt",
            bytes: Data(Self.sampleRSM.utf8), workflow: "rsm", channels: nil, conditions: [:]
        )
        let hit = try #require(try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: env.s.root, libraryAccess: LibraryStore(), textTokens: ["rsm"], numericTerms: [], displayNameByID: [:]
        ).first)

        let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        store.lastLibraryRootPath = env.s.root.path
        #expect(store.usesFormalPlotSave(isV2Library: true))
        #expect(store.formalPlotUnavailableReason(currentRootURL: env.s.root, isV2Library: true) != nil)

        store.runAnalysis(selectedHitsSnapshot: .init(
            workflowID: WorkflowKey.rsm.rawValue, queryText: "rsm", selectedIDs: [hit.id], selectedHits: [hit],
            sourceHitCount: 1, selectionSource: .canonicalSnapshot
        ))
        try await waitUntil { !store.isAnalyzing && store.latestCandidate != nil }

        #expect(store.formalPlotUnavailableReason(currentRootURL: env.s.root, isV2Library: true) == nil)
        #expect(store.formalPlotSaveSubject?.workflowLabel == "RSM")
        #expect(store.formalPlotSaveSubject?.inputs == [PlotInputKey(datasetID: stored.datasetIDs[0], channelID: measurementFileChannelID)])

        // 1. Save as New Plot.
        var completed = false
        store.saveFormalPlot(mode: .new, currentRootURL: env.s.root, service: env.service) { completed = true }
        try await waitUntil { !store.isSavingFormalPlot && completed }

        let firstTarget = try #require(store.openedFormalPlot)
        #expect(firstTarget.expectedRevision == 1)
        #expect(store.saveMessage == "Saved a new plot to the Library.")

        // 2. Change display setting, wait for rerender, and Replace Plot.
        store.updateHeatmapZLabel("Intensity (cps)")
        try await waitUntil { store.latestCandidate?.payload.zLabel == "Intensity (cps)" }

        completed = false
        store.saveFormalPlot(mode: .replace(firstTarget), currentRootURL: env.s.root, service: env.service) { completed = true }
        try await waitUntil { !store.isSavingFormalPlot && completed }

        let secondTarget = try #require(store.openedFormalPlot)
        #expect(secondTarget.plotID == firstTarget.plotID)
        #expect(secondTarget.expectedRevision == 2)
        #expect(store.saveMessage == "Replaced the plot in the Library.")

        // 3. Reopen into a fresh store restores display state, view, and replace target.
        let loaded = try env.service.loadPlot(plotID: secondTarget.plotID, rootURL: env.s.root)
        let manifest = try RSMPlotCodec.decode(files: loaded.files).manifest
        #expect(manifest.displayState.zLabelOverride == "Intensity (cps)")

        let reopened = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        reopened.prepareToOpenFormalPlot(manifest: manifest, target: secondTarget, libraryRootPath: env.s.root.path)
        #expect(reopened.activeView == .hl)
        #expect(reopened.heatmapDisplayState.zLabelOverride == "Intensity (cps)")
        #expect(reopened.openedFormalPlot == secondTarget)

        // 4. The app-level dispatch exports the stored plot as PDF and opens it in the RSM Workbench.
        let exported = try #require(try FormalPlotAppDispatcher.renderPDF(loaded: loaded, styleDefaults: [:]))
        #expect(exported.fallbackName == "RSM Plot.pdf")
        #expect(String(decoding: exported.pdf.prefix(4), as: UTF8.self) == "%PDF")

        let workbench = WorkbenchFeatureStore(libraryRepository: LibraryRepository(persistence: LocalPersistenceStub(archivedRecords: [], projects: [])))
        let failure = try FormalPlotAppDispatcher.openRSMPlot(
            loaded: loaded, target: secondTarget, rootURL: env.s.root, service: env.service, workbench: workbench
        ) { hits, wf in
            // The search and selection state the app's handoff coordinator sets before Analyze runs.
            workbench.restoreSearchState(results: hits, queryText: wf, for: wf, message: "Opened saved plot.")
            workbench.seedSelection(Set(hits.map(\.id)), hits: hits, for: wf)
        }
        #expect(failure == nil)

        // The re-run analysis (runAnalysis → showCurrentPage) must keep the replace target.
        let opened = workbench.rsmWorkspace
        try await waitUntil { !opened.isAnalyzing && opened.latestCandidate != nil }
        #expect(opened.analysisCapture?.datasetID == stored.datasetIDs[0])
        #expect(opened.openedFormalPlot == secondTarget)
        #expect(opened.heatmapDisplayState.zLabelOverride == "Intensity (cps)")
        #expect(opened.formalPlotUnavailableReason(currentRootURL: env.s.root, isV2Library: true) == nil)

        reopened.clearPlot()
        #expect(reopened.openedFormalPlot == nil)
        #expect(reopened.analysisCapture == nil)
        #expect(reopened.latestCandidate == nil)
    }

    private static func holdWriteLease(_ env: WP3CatalogTests.Env) throws -> URL {
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "rsmlease_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: env.s.root) == .writable)
        env.s.service.writeLease = lease
        return lockDir
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(60),
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out waiting for RSM async operation")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
