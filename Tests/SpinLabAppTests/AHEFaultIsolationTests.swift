import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Acceptance tests for #695: AHE fault isolation, single-pass immutable preprocessing,
/// render-failure preservation, save honesty, and stale-run rejection.
@MainActor
@Suite("AHE fault isolation and single-pass preprocessing", .serialized)
struct AHEFaultIsolationTests {

    private struct InjectedRenderError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private final class CallCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() -> Int {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            return count
        }
        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    private let header = "Comment,Time Stamp (sec),Status (code),Temperature (K),Magnetic Field (Oe),Sample Position (deg),Bridge 1 Resistivity (Ohm),Bridge 1 Excitation (uA),Bridge 2 Resistivity (Ohm),Bridge 2 Excitation (uA),Bridge 3 Resistivity (Ohm),Bridge 3 Excitation (uA),Bridge 4 Resistivity (Ohm),Bridge 4 Excitation (uA),Bridge 1 Std. Dev. (Ohm),Bridge 2 Std. Dev. (Ohm),Bridge 3 Std. Dev. (Ohm),Bridge 4 Std. Dev. (Ohm),Number of Readings,Bridge 1 Resistance (Ohms),Bridge 2 Resistance (Ohms),Bridge 3 Resistance (Ohms),Bridge 4 Resistance (Ohms)"

    private func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(
            path: "spinlab-ahe-fault-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func loop(scale: Double = 1.0) -> String {
        let fields: [Double] = [-5000, -2500, -500, 0, 500, 2500, 5000, 2500, 500, 0, -500, -2500]
        let rows = fields.enumerated().map { index, h -> String in
            let r = ((h > 0 ? 0.2 : -0.2) + h * 1e-5 + (index > 6 ? 0.02 : 0)) * scale
            return ",\(index),4449,80.0,\(h),0,\(r),500,,,,,,,,,,,25,\(r),,,"
        }
        return "[Header]\nTITLE, test\nBYAPP, Resistivity, 2.1, 1.0\nINFO, Ohm, Sample1 Units\n[Data]\n\(header)\n" + rows.joined(separator: "\n")
    }

    private func hit(file: URL, key: String = "PN31|o|STO|111") -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: "/tmp/\(key)-\(file.lastPathComponent).spinlab.json",
            measurementFilePath: file.path, sourceFilePath: file.path,
            workflowID: "ahe", workflowDisplayName: "AHE", workflowCanonicalID: "ahe",
            batchID: "PN31", sampleKey: key, sampleSubstrate: "STO111",
            conditions: ["temperature": "80K"], channels: ["ch1"], appliedAt: .distantPast
        )
    }

    private func snapshot(_ hits: [WorkflowMeasurementSearchHit]) -> WorkbenchSelectedHitsSnapshot {
        WorkbenchSelectedHitsSnapshot(
            workflowID: WorkflowKey.ahe.rawValue, queryText: "",
            selectedIDs: Set(hits.map(\.id)), selectedHits: hits,
            sourceHitCount: hits.count, selectionSource: .canonicalSnapshot
        )
    }

    private func settle(_ store: AHEWorkspaceStore) async throws {
        var attempts = 0
        while (store.isPlotRendering || store.isDisplayRendering) && attempts < 200 {
            try await Task.sleep(nanoseconds: 50_000_000)
            attempts += 1
        }
    }

    @Test("Metric failure through normal AHE entry keeps plottable curves and never fabricates 0")
    func metricFailureKeepsCurvesPlottable() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop().write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        store.metricExtractor = { _ in .failure(.unparseableLabels(["injected-metric-fault"])) }

        let h = hit(file: file)
        store.cachedSearchResults = [h]
        store.runAnalysis(selectedHitsSnapshot: snapshot([h]))
        try await settle(store)

        #expect(!store.isPlotRendering)
        #expect(!store.isDisplayRendering)
        #expect(store.activeChartPNG != nil, "plottable curve must still render when metrics fail")
        #expect(store.lastExtractedMetrics.isEmpty, "failed metrics must never become 0")
        let offer = store.resultOffer(sampleKey: h.sampleKey, metric: .hc)
        #expect(offer.candidates.isEmpty)
        #expect(offer.unavailableReason?.contains("injected-metric-fault") == true)
        #expect(store.plotMessage?.contains("metric warning") == true)
        #expect(store.warningLog.entries.contains { $0.source == "Metrics" })
    }

    @Test("Partial metric extraction keeps independent valid metrics while reporting unparseable labels")
    func partialMetricExtractionPreservesIndependentMetrics() {
        let valid = WorkbenchPlotSeries(
            label: "SK-A | ch1",
            x: [-1.0, -0.5, 0.0, 0.5, 1.0, 0.5, 0.0, -0.5],
            y: [-0.5, -0.5, -0.5, 0.5, 0.5, 0.5, 0.5, -0.5],
            sampleID: "SK-A"
        )
        let invalid = WorkbenchPlotSeries(label: "", x: [0.0, 1.0], y: [0.0, 1.0], sampleID: nil)
        let partial = ExtractAHEMetricsUseCase.extractPartialMetricsPerSeries(from: [valid, invalid])

        #expect(partial.metrics["SK-A"] != nil)
        #expect(partial.failedLabels == ["<empty>"])
    }

    @Test("Render failure keeps already-succeeded metrics, exits busy state, and supports retry")
    func renderFailurePreservesMetricsAndRetries() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop().write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        let renderAttempts = CallCounter()
        store.renderPipeline = { input in
            if renderAttempts.increment() == 1 {
                throw InjectedRenderError(message: "injected-render-failure")
            }
            return try WorkbenchRenderPipeline.render(input)
        }

        let h = hit(file: file)
        store.cachedSearchResults = [h]
        store.runAnalysis(selectedHitsSnapshot: snapshot([h]))
        try await settle(store)

        #expect(!store.isPlotRendering)
        #expect(!store.isDisplayRendering)
        #expect(store.activeChartPNG == nil)
        #expect(store.plotMessage?.contains("injected-render-failure") == true)
        let failedRunMetric = try #require(store.lastExtractedMetrics[h.sampleKey])
        let offerAfterRenderFailure = store.resultOffer(sampleKey: h.sampleKey, metric: .hc)
        #expect(offerAfterRenderFailure.candidates.first?.value == failedRunMetric.hc)

        // Retry succeeds cleanly using the same store.
        store.runAnalysis(selectedHitsSnapshot: snapshot([h]))
        try await settle(store)
        #expect(!store.isPlotRendering)
        #expect(!store.isDisplayRendering)
        #expect(store.activeChartPNG != nil)
        #expect(store.lastExtractedMetrics[h.sampleKey] == failedRunMetric)
        #expect(renderAttempts.value == 2)
    }

    @Test("Save failure never reports success or consumes pending overrides")
    func saveFailureNeverReportsSuccess() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop().write(to: file, atomically: true, encoding: .utf8)
        // Point library root at a regular file so directory writes must fail closed.
        let blockingFile = dir.appending(path: "not-a-directory")
        try "blocker".write(to: blockingFile, atomically: true, encoding: .utf8)

        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        store.lastLibraryRootPath = blockingFile.path
        let h = hit(file: file)
        store.cachedSearchResults = [h]
        store.runAnalysis(selectedHitsSnapshot: snapshot([h]))
        try await settle(store)
        #expect(store.activeChartPNG != nil)

        store.updateHcCandidate(rawValue: "0.015", rawReason: "manual")
        let beforePersistCount = store.persistCount
        var done = false
        store.persistToLibrary { done = true }
        let completed = await MainActorPolling.wait(polls: 200, interval: .milliseconds(25)) { done }
        #expect(completed)

        guard case .failure = store.persistenceOutcome else {
            Issue.record("Expected .failure persistenceOutcome, got \(String(describing: store.persistenceOutcome))")
            return
        }
        #expect(store.saveMessage?.hasPrefix("Save failed:") == true)
        #expect(store.persistCount == beforePersistCount)
        #expect(store.pendingMetricOverride?.proposedValue == 0.015)
    }

    @Test("Background correction runs once per analysis and zero times on color-only rerender")
    func singlePassCorrectionAndNoColorRecompute() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop().write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        let correctionCalls = CallCounter()
        store.backgroundCorrector = { series in
            _ = correctionCalls.increment()
            return AHEBackgroundCorrectionUseCase().correctedSeries(series)
        }

        let h = hit(file: file)
        store.cachedSearchResults = [h]
        store.runAnalysis(selectedHitsSnapshot: snapshot([h]))
        try await settle(store)

        #expect(correctionCalls.value == 1, "correction must run exactly once per analysis")
        #expect(store.activeChartPNG != nil)
        let metricsBefore = store.lastExtractedMetrics

        // Color-only rerender must reuse cachedCorrectedSeries without calling background correction.
        store.tabs.chartStyleOverrides["seriesColorHex"] = "#FF0000"
        store.rerenderForStyleChange()
        try await settle(store)

        #expect(correctionCalls.value == 1, "color-only rerender must not recompute background correction")
        #expect(store.lastExtractedMetrics == metricsBefore)
    }

    @Test("Slow stale run never overwrites a newer run's metrics or curves")
    func staleSlowRunIsRejected() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = dir.appending(path: "a.dat"); try loop(scale: 1.0).write(to: fileA, atomically: true, encoding: .utf8)
        let fileB = dir.appending(path: "b.dat"); try loop(scale: 3.0).write(to: fileB, atomically: true, encoding: .utf8)
        let hitA = hit(file: fileA, key: "SAMPLE-A|o|STO|111")
        let hitB = hit(file: fileB, key: "SAMPLE-B|o|STO|111")

        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        let correctionCalls = CallCounter()
        let first = DispatchSemaphore(value: 0)
        let second = DispatchSemaphore(value: 0)
        store.backgroundCorrector = { series in
            let gate = correctionCalls.increment() == 1 ? first : second
            _ = gate.wait(timeout: .now() + 10)
            return AHEBackgroundCorrectionUseCase().correctedSeries(series)
        }

        store.cachedSearchResults = [hitA, hitB]
        store.runAnalysis(selectedHitsSnapshot: snapshot([hitA]))
        let old = store.plotTask
        let enteredA = await MainActorPolling.wait(polls: 200, interval: .milliseconds(25)) { correctionCalls.value == 1 }
        #expect(enteredA)
        store.runAnalysis(selectedHitsSnapshot: snapshot([hitB]))
        let enteredB = await MainActorPolling.wait(polls: 200, interval: .milliseconds(25)) { correctionCalls.value == 2 }
        #expect(enteredB)
        first.signal()
        await old?.value
        #expect(store.isPlotRendering)
        second.signal()
        await store.plotTask?.value
        #expect(!store.isPlotRendering)
        #expect(!store.isDisplayRendering)
        #expect(store.lastExtractedMetrics[hitB.sampleKey] != nil)
        #expect(store.lastExtractedMetrics[hitA.sampleKey] == nil)
        #expect(store.lastRenderedSampleKeys == [hitB.sampleKey])
    }
    @Test(arguments: [0,1,2])
    func insufficientPairs(mode: Int) async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = hit(file: dir.appending(path: "a.dat"))
        let b = hit(file: dir.appending(path: "b.dat"), key: "B|o|STO|111")
        let data = loop().split(separator: "\n").prefix(7).joined(separator: "\n")
        try (data + (mode == 0 ? "" : "\n,1,4449,80.0,,0,0.2,500,,,,,,,,,,,25,0.2,,,")).write(toFile: a.measurementFilePath, atomically: true, encoding: .utf8)
        try loop().write(toFile: b.measurementFilePath, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: "ahe")
        store.librarySessionProvider = { "test" }
        store.lastLibraryRootPath = dir.path
        store.cachedSearchResults = mode == 2 ? [a,b] : [a]
        store.runAnalysis(selectedHitsSnapshot: snapshot(store.cachedSearchResults))
        await store.plotTask?.value
        #expect(store.lastExtractedMetrics[a.sampleKey] == nil)
        #expect(store.resultOffer(sampleKey: a.sampleKey, metric: .hc).candidates.isEmpty)
        #expect(store.activeChartPNG != nil)
        #expect(store.plotMessage?.contains("two") == true)
        if mode == 2 { #expect(store.lastExtractedMetrics[b.sampleKey] != nil) }
        #expect(store.resultOffer(sampleKey: a.sampleKey, metric: .rAHE).candidates.isEmpty)
        if store.activeChartPNG != nil {
            var done = false
            store.persistToLibrary { done = true }
            _ = await MainActorPolling.wait(polls: 200, interval: .milliseconds(25)) { done }
            try #require(done)
            guard case .success = store.persistenceOutcome else {
                Issue.record("Expected temporary library save to succeed")
                return
            }
            let layout = LibraryArtifactLayout(pathResolver: LibraryPathResolver(libraryRootURL: dir))
            let dataStore = LibraryMeasurementDataStore(layout: layout)
            let records = try dataStore.loadForMutation(sampleKey: a.sampleKey).records
            #expect(records.isEmpty)
            if mode == 2 {
                let valid = try dataStore.loadForMutation(sampleKey: b.sampleKey).records
                #expect(valid.count == 2)
                #expect(!store.resultOffer(sampleKey: b.sampleKey, metric: .hc).candidates.isEmpty)
            }
        }
    }

    @Test(arguments: [false,true])
    func cancelledRun(render: Bool) async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat")
        try loop().write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: "ahe")
        let gate = DispatchSemaphore(value: 0)
        let entered = CallCounter()
        if render {
            store.renderPipeline = { input in
                if entered.increment() == 1 {
                    _ = gate.wait(timeout: .now() + 10)
                    throw InjectedRenderError(message: "late")
                }
                return try WorkbenchRenderPipeline.render(input)
            }
        } else {
            store.backgroundCorrector = { series in
                if entered.increment() == 1 { _ = gate.wait(timeout: .now() + 10) }
                return AHEBackgroundCorrectionUseCase().correctedSeries(series)
            }
        }
        store.cachedSearchResults = [hit(file: file)]
        let input = snapshot(store.cachedSearchResults)
        store.runAnalysis(selectedHitsSnapshot: input)
        let old = store.plotTask
        let paused = await MainActorPolling.wait(polls: 200, interval: .milliseconds(25)) { entered.value == 1 }
        #expect(paused)
        store.loadPack(id: UUID()) { _,_ in }
        #expect(!store.isPlotRendering)
        gate.signal()
        await old?.value
        #expect(store.analysisMessage == "Pack not found.")
        #expect(!store.isPlotRendering)
        #expect(store.plotMessage?.contains("late") != true)
        store.runAnalysis(selectedHitsSnapshot: input)
        await store.plotTask?.value
        #expect(store.activeChartPNG != nil)
        try FileManager.default.removeItem(at: file)
        store.cachedSearchResults = [hit(file: file, key: "B|o|STO|111")]
        store.runAnalysis(selectedHitsSnapshot: snapshot(store.cachedSearchResults))
        await store.plotTask?.value
        store.rerenderForStyleChange()
        await store.plotTask?.value
        #expect(store.activeChartManifestPayload?.series.isEmpty != false)
        #expect(store.lastRenderedSampleKeys.isEmpty)
        #expect(store.lastExtractedMetrics.isEmpty)
        #expect(store.resultOffer(sampleKey: hit(file: file).sampleKey, metric: .hc).candidates.isEmpty)
        #expect(store.buildActiveChartMetrics().isEmpty)
    }
}
