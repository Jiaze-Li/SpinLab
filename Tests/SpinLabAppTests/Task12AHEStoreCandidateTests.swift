import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Task 12: candidates produced by a real AHE Analyze run and their invalidation.
@MainActor
@Suite("Task 12 AHE store candidates", .serialized)
struct Task12AHEStoreCandidateTests {

    private let header = "Comment,Time Stamp (sec),Status (code),Temperature (K),Magnetic Field (Oe),Sample Position (deg),Bridge 1 Resistivity (Ohm),Bridge 1 Excitation (uA),Bridge 2 Resistivity (Ohm),Bridge 2 Excitation (uA),Bridge 3 Resistivity (Ohm),Bridge 3 Excitation (uA),Bridge 4 Resistivity (Ohm),Bridge 4 Excitation (uA),Bridge 1 Std. Dev. (Ohm),Bridge 2 Std. Dev. (Ohm),Bridge 3 Std. Dev. (Ohm),Bridge 4 Std. Dev. (Ohm),Number of Readings,Bridge 1 Resistance (Ohms),Bridge 2 Resistance (Ohms),Bridge 3 Resistance (Ohms),Bridge 4 Resistance (Ohms)"

    private func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "spinlab-t12-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A small hysteresis-like loop; `bridge2` also fills Bridge 2 so a second channel has data.
    private func loop(bridge2: Bool) -> String {
        let fields: [Double] = [-5000, -2500, -500, 0, 500, 2500, 5000, 2500, 500, 0, -500, -2500]
        let rows = fields.enumerated().map { index, h -> String in
            let r = (h > 0 ? 0.2 : -0.2) + h * 1e-5 + (index > 6 ? 0.02 : 0)
            let b2 = bridge2 ? "\(r * 2)" : ""
            return ",\(index),4449,80.0,\(h),0,\(r),500,\(b2),\(bridge2 ? "500" : ""),,,,,,,,,25,\(r),\(b2),,"
        }
        return "[Header]\nTITLE, test\nBYAPP, Resistivity, 2.1, 1.0\nINFO, Ohm, Sample1 Units\n[Data]\n\(header)\n" + rows.joined(separator: "\n")
    }

    private func hit(file: URL, key: String = "PN31|o|STO|111", channels: [String] = ["ch1"], temp: String = "80K") -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: "/tmp/\(key)-\(file.lastPathComponent).spinlab.json",
            measurementFilePath: file.path, sourceFilePath: file.path,
            workflowID: "ahe", workflowDisplayName: "AHE", workflowCanonicalID: "ahe",
            batchID: "PN31", sampleKey: key, sampleSubstrate: "STO111",
            conditions: ["temperature": temp], channels: channels, appliedAt: .distantPast)
    }

    private func run(_ store: AHEWorkspaceStore, hits: [WorkflowMeasurementSearchHit]) async throws {
        store.cachedSearchResults = hits
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            workflowID: WorkflowKey.ahe.rawValue, queryText: "", selectedIDs: Set(hits.map(\.id)),
            selectedHits: hits, sourceHitCount: hits.count, selectionSource: .canonicalSnapshot))
        try await settle(store)
    }

    private func settle(_ store: AHEWorkspaceStore) async throws {
        var attempts = 0
        while store.isPlotRendering && attempts < 200 {
            try await Task.sleep(nanoseconds: 50_000_000)
            attempts += 1
        }
    }

    private func independentMetrics(_ store: AHEWorkspaceStore, key: String) throws -> AHEExtractedMetric {
        let corrected = AHEBackgroundCorrectionUseCase().correctedSeries(try #require(store.ingestionResult).series)
        return try #require(ExtractAHEMetricsUseCase.extractPartialMetricsPerSeries(from: corrected).metrics[key])
    }

    @Test("a real Analyze run offers Hc and R_AHE equal to the unchanged extractor output, with source and conditions")
    func candidateMatchesExtractor() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop(bridge2: false).write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        let h = hit(file: file)
        try await run(store, hits: [h])

        let expected = try independentMetrics(store, key: h.sampleKey)
        let hcOffer = store.resultOffer(sampleKey: h.sampleKey, metric: .hc)
        let raheOffer = store.resultOffer(sampleKey: h.sampleKey, metric: .rAHE)
        let hc = try #require(hcOffer.candidates.first)
        let rahe = try #require(raheOffer.candidates.first)
        #expect(hc.value == expected.hc && hc.unit == "T" && hc.origin == .computed)
        #expect(rahe.value == expected.rAHE && rahe.unit == "Ω")
        #expect(hc.conditions == ["temperature": "80K"])
        #expect(hc.inputSummary == "a.dat · ch1")
        #expect(hc.sourceBatchID == "PN31" && hc.sourceSampleKey == h.sampleKey)
        #expect(store.isCurrent(hc) && store.isCurrent(rahe))
        #expect(hcOffer.candidates.count == 1, "no override, so only the computed value")
    }

    @Test("two channels of one Sample are refused with a reason")
    func multiChannelRefused() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop(bridge2: true).write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        let h = hit(file: file, channels: ["ch1", "ch2"])
        try await run(store, hits: [h])
        let offer = store.resultOffer(sampleKey: h.sampleKey, metric: .hc)
        #expect(offer.candidates.isEmpty)
        #expect(offer.unavailableReason?.contains("2 curves") == true)
    }

    @Test("when the first input yields no curve, conditions come from the input that actually produced the curve")
    func conditionsFromSurvivor() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let bad = dir.appending(path: "bad.dat"); try "not a PPMS file".write(to: bad, atomically: true, encoding: .utf8)
        let good = dir.appending(path: "good.dat"); try loop(bridge2: false).write(to: good, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        let first = hit(file: bad, temp: "10K"), second = hit(file: good, temp: "80K")
        try await run(store, hits: [first, second])
        let candidate = try #require(store.resultOffer(sampleKey: first.sampleKey, metric: .hc).candidates.first)
        #expect(candidate.conditions == ["temperature": "80K"])
        #expect(candidate.inputSummary == "good.dat · ch1")
    }

    @Test("a new run, clear, cancel and Pack restore make earlier candidates stale")
    func invalidation() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop(bridge2: false).write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        let h = hit(file: file)
        try await run(store, hits: [h])
        let first = try #require(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.first)
        #expect(store.isCurrent(first))

        // Run start: stale immediately and no offer while rendering.
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            workflowID: WorkflowKey.ahe.rawValue, queryText: "", selectedIDs: [h.id], selectedHits: [h],
            sourceHitCount: 1, selectionSource: .canonicalSnapshot))
        #expect(store.isPlotRendering)
        #expect(!store.isCurrent(first))
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.isEmpty)
        try await settle(store)
        let second = try #require(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.first)
        #expect(second.runToken != first.runToken && !store.isCurrent(first) && store.isCurrent(second))

        // Cancel.
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            workflowID: WorkflowKey.ahe.rawValue, queryText: "", selectedIDs: [h.id], selectedHits: [h],
            sourceHitCount: 1, selectionSource: .canonicalSnapshot))
        store.cancelInflightWork()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!store.isCurrent(second))

        // Clear.
        try await run(store, hits: [h])
        let third = try #require(store.resultOffer(sampleKey: h.sampleKey, metric: .rAHE).candidates.first)
        store.clearPlot()
        #expect(!store.isCurrent(third))
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .rAHE).candidates.isEmpty)
    }

    @Test("Pack restore with a cached ingestion never produces a candidate, even for a previously analysed Sample")
    func packRestoreProducesNoCandidate() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop(bridge2: false).write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        let h = hit(file: file)
        try await run(store, hits: [h])
        let before = try #require(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.first)

        let ingestion = try #require(store.ingestionResult)
        let config = AHEPackConfig(titleTemplate: "#tab #sample", showPlotGrid: false)
        let result = AHEPackResult(ingestionResult: ingestion)
        let pack = try AnalysisPack(label: "p", workflowID: "ahe", filePaths: [file.path], sampleKeys: [h.sampleKey], config: config, result: result)
        store.restoreFromPack(config: config, result: result, pack: pack, restoreSearchState: { _, _ in }, seedSelection: { _, _ in })
        #expect(!store.isCurrent(before))
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.isEmpty)
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .rAHE).unavailableReason != nil)
    }

    @Test("override candidates need a finite value from the current run; edits and re-analysis make them stale")
    func overrideCandidates() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop(bridge2: false).write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.librarySessionProvider = { "session-1" }
        let h = hit(file: file)
        try await run(store, hits: [h])

        store.updateHcCandidate(rawValue: "nan", rawReason: "x")
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.count == 1, "nan is not a candidate")
        store.updateHcCandidate(rawValue: "inf", rawReason: "x")
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.count == 1)

        store.updateHcCandidate(rawValue: "0.012", rawReason: "checked by eye")
        let offer = store.resultOffer(sampleKey: h.sampleKey, metric: .hc)
        #expect(offer.candidates.count == 2)
        let computed = offer.candidates[0], corrected = offer.candidates[1]
        #expect(computed.origin == .computed)
        #expect(corrected.origin == .manualOverride(reason: "checked by eye") && corrected.value == 0.012)
        #expect(store.isCurrent(computed) && store.isCurrent(corrected))
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .rAHE).candidates.count == 1, "Hc override does not leak to R_AHE")

        // Editing the override makes the older panel input stale; the computed value too (panel was opened with both).
        store.updateHcCandidate(rawValue: "0.013", rawReason: "again")
        #expect(!store.isCurrent(corrected))

        // Re-analysis: the draft belongs to the old run and is not offered next to the new computed value.
        let kept = try #require(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.last)
        try await run(store, hits: [h])
        #expect(!store.isCurrent(kept))
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.count == 1)
    }

    @Test("switching Library after Analyze makes the earlier candidates unavailable")
    func librarySwitchInvalidates() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop(bridge2: false).write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        var session: String? = "session-1"
        store.librarySessionProvider = { session }
        let h = hit(file: file)
        try await run(store, hits: [h])
        let candidate = try #require(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.first)
        #expect(store.isCurrent(candidate))
        session = "session-2"
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.isEmpty)
        #expect(!store.isCurrent(candidate))
        session = nil
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.isEmpty)
    }

    @Test("a Library switch while Analyze is running leaves its candidates unusable")
    func librarySwitchDuringRun() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.dat"); try loop(bridge2: false).write(to: file, atomically: true, encoding: .utf8)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        var session: String? = "session-1"
        store.librarySessionProvider = { session }
        let h = hit(file: file)
        store.cachedSearchResults = [h]
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            workflowID: WorkflowKey.ahe.rawValue, queryText: "", selectedIDs: [h.id],
            selectedHits: [h], sourceHitCount: 1, selectionSource: .canonicalSnapshot))
        session = "session-2"   // switched before the run finished
        try await settle(store)
        #expect(store.resultOffer(sampleKey: h.sampleKey, metric: .hc).candidates.isEmpty)
    }

    // MARK: - Saved metrics belong to the analysis being saved

    private let sampleB = "PN32|o|STO|111"

    private func save(_ store: AHEWorkspaceStore) async throws {
        var done = false
        store.persistToLibrary { done = true }
        let completed = await MainActorPolling.wait(polls: 600, interval: .milliseconds(25)) { done }
        #expect(completed)
        guard case .success = store.persistenceOutcome else {
            Issue.record("save failed: \(store.saveMessage ?? "-")"); return
        }
    }

    private func records(_ library: URL, _ key: String) throws -> [WorkbenchMetricRecord] {
        let layout = LibraryArtifactLayout(pathResolver: LibraryPathResolver(libraryRootURL: library))
        return try LibraryMeasurementDataStore(layout: layout).loadForMutation(sampleKey: key).records
    }

    private func loopFile(_ dir: URL, _ name: String, scale: Double = 1) throws -> URL {
        let file = dir.appending(path: name)
        var text = loop(bridge2: false)
        if scale != 1 { text = text.replacingOccurrences(of: ",500,", with: ",\(500 * scale),") }
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    @Test("an override confirmed for one analysis is never saved with a later one")
    func overrideBelongsToItsAnalysisRun() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let library = dir.appending(path: "library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.lastLibraryRootPath = library.path
        let a = hit(file: try loopFile(dir, "a.dat"))
        let b = hit(file: try loopFile(dir, "b.dat"), key: sampleB)

        try await run(store, hits: [a])
        store.updateHcCandidate(rawValue: "0.012", rawReason: "A by eye")
        store.updateRAHECandidate(rawValue: "7", rawReason: "A by eye")

        // single A → single B
        try await run(store, hits: [b])
        try await save(store)
        let first = try records(library, sampleB)
        #expect(first.count == 2)
        #expect(first.allSatisfy { $0.overrideInfo == nil && $0.value != 0.012 && $0.value != 7 })
        #expect(store.pendingMetricOverride?.proposedValue == 0.012, "typed value is retained")
        #expect(store.pendingRAHEOverride?.proposedValue == 7)

        // single → multi → single, then the same input again
        for hits in [[a, b], [a], [a]] {
            try await run(store, hits: hits)
            if hits.count > 1 {
                store.reconfirmOverride(.hc)
                store.updateRAHECandidate(rawValue: "8", rawReason: "typed with two samples")
            }
            #expect(!store.buildActiveChartMetrics().isEmpty)
            #expect(store.buildActiveChartMetrics().allSatisfy { $0.overrideInfo == nil })
        }

        // Re-entering the same text is not a confirmation; Confirm is.
        store.updateHcCandidate(rawValue: "0.012", rawReason: "A by eye")
        #expect(store.applicableOverride(.hc) == nil)
        store.reconfirmOverride(.hc)
        try await save(store)
        let hc = try #require(try records(library, a.sampleKey).last { $0.metric == AHEDataFieldKey.hc.rawValue })
        #expect(hc.value == 0.012 && hc.overrideInfo?.reason == "A by eye")
        #expect(store.pendingMetricOverride == nil, "a saved override is consumed")
        #expect(store.pendingRAHEOverride != nil, "the unconfirmed one is retained")
    }

    @Test("a restored Pack saves no metrics computed by an earlier analysis")
    func restoredPackSavesNoEarlierMetrics() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let library = dir.appending(path: "library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.lastLibraryRootPath = library.path
        let file = try loopFile(dir, "a.dat")
        let h = hit(file: file)
        try await run(store, hits: [h])
        store.updateHcCandidate(rawValue: "0.012", rawReason: "by eye")

        let ingestion = try #require(store.ingestionResult)
        let config = AHEPackConfig(titleTemplate: "#tab #sample", showPlotGrid: false)
        let result = AHEPackResult(ingestionResult: ingestion)
        let pack = try AnalysisPack(label: "p", workflowID: "ahe", filePaths: [file.path], sampleKeys: [h.sampleKey], config: config, result: result)
        store.restoreFromPack(config: config, result: result, pack: pack, restoreSearchState: { _, _ in }, seedSelection: { _, _ in })
        let rendered = await MainActorPolling.wait(polls: 600, interval: .milliseconds(25)) {
            !store.isPlotRendering && store.activeChartPNG != nil && store.activeChartManifestPayload != nil
        }
        #expect(rendered)

        // The restore itself retires the run the override was entered for.
        #expect(store.hcOverrideRunToken != store.resultRunToken)
        #expect(store.applicableOverride(.hc) == nil)
        #expect(store.buildActiveChartMetrics().isEmpty)
        try await save(store)
        #expect(try records(library, h.sampleKey).isEmpty)
        #expect(store.pendingMetricOverride != nil, "an override that was not saved is retained")
    }

    @Test("a legacy Pack re-analyses on restore and saves only that analysis, without the earlier override")
    func legacyPackRestoreSavesItsOwnAnalysis() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let library = dir.appending(path: "library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let store = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        store.lastLibraryRootPath = library.path
        let a = hit(file: try loopFile(dir, "a.dat"))
        let b = hit(file: try loopFile(dir, "b.dat"), key: sampleB)
        try await run(store, hits: [a])
        store.updateHcCandidate(rawValue: "0.012", rawReason: "A by eye")

        let selection = SelectionReadingFake()
        store.selectionReading = selection
        let config = AHEPackConfig(
            titleTemplate: "#tab #sample", showPlotGrid: false,
            cachedSearchResults: [b], selectedSearchResultIDs: [b.id])
        let result = AHEPackResult(ingestionResult: nil)
        let pack = try AnalysisPack(label: "p", workflowID: "ahe", filePaths: [b.measurementFilePath], sampleKeys: [b.sampleKey], config: config, result: result)
        store.restoreFromPack(config: config, result: result, pack: pack, restoreSearchState: { _, _ in }) { ids, _ in
            selection.idsByWorkflow[.ahe] = ids
        }
        try await settle(store)

        try await save(store)
        let saved = try records(library, sampleB)
        #expect(saved.count == 2)
        #expect(saved.allSatisfy { $0.overrideInfo == nil && $0.value != 0.012 })
        #expect(try records(library, a.sampleKey).isEmpty)
        #expect(store.pendingMetricOverride != nil)
    }
}
