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
        store.backgroundCorrector = { series in
            if correctionCalls.increment() == 1 {
                Thread.sleep(forTimeInterval: 0.25)
            }
            return AHEBackgroundCorrectionUseCase().correctedSeries(series)
        }

        store.cachedSearchResults = [hitA, hitB]
        store.runAnalysis(selectedHitsSnapshot: snapshot([hitA]))
        // Wait briefly so run A is already inside background correction, then supersede with run B.
        try await Task.sleep(nanoseconds: 50_000_000)
        store.runAnalysis(selectedHitsSnapshot: snapshot([hitB]))
        try await settle(store)
        // Allow run A's background thread to finish returning late.
        try await Task.sleep(nanoseconds: 350_000_000)

        #expect(!store.isPlotRendering)
        #expect(!store.isDisplayRendering)
        #expect(store.lastExtractedMetrics[hitB.sampleKey] != nil)
        #expect(store.lastExtractedMetrics[hitA.sampleKey] == nil)
        #expect(store.lastRenderedSampleKeys == [hitB.sampleKey])
    }
}
