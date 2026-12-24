import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// The AFM workspace from the file to the saved Plot, through `AFMWorkspaceStore`: Analyze, default channel,
/// Plane Level / Line Flatten / Zero toggles without reading the file again, restore and Save to Library.
/// The input is a synthetic `.ibw` file, so it runs on every Mac. `AFMRealDataAcceptanceTests` reads real files.
@Suite("AFM workspace end-to-end")
struct AFMWorkspaceEndToEndTests {

    /// Writes one scan into a folder of its own, which the caller deletes.
    private func writeScan() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("afm-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Scan.ibw")
        try IBWFixtureBuilder.asylumScan(low: -2, high: 6).write(to: url)
        return url
    }

    /// Generous turn budgets, because the full suite runs in parallel; counting main-actor turns via
    /// `MainActorPolling` avoids expiring on queue delay.
    @MainActor
    private func waitUntil(polls: Int = 4_500, predicate: () -> Bool) async {
        if await MainActorPolling.wait(polls: polls, interval: .milliseconds(20), until: predicate) {
            return
        }
        Issue.record("Timed out waiting for condition.")
    }

    @MainActor
    @Test(
        "Analyze -> default Height channel -> Plane Level / Line Flatten / Zero toggles rerender without re-reading the file"
    )
    func endToEndWorkspaceSmoke() async throws {
        let url = try writeScan()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = AFMWorkspaceStore(workflowID: "afm")
        let hit = WorkflowMeasurementSearchHit(
            sidecarPath: "\(url.path).spinlab.json", measurementFilePath: url.path, sourceFilePath: url.path,
            workflowID: "afm", workflowDisplayName: "AFM", workflowCanonicalID: "afm",
            batchID: "B1", sampleKey: "B1|b|STO|001", sampleSubstrate: "STO",
            conditions: [:], channels: [], appliedAt: .distantPast
        )
        let snapshot = WorkbenchSelectedHitsSnapshot(
            workflowID: "afm", queryText: "", selectedIDs: [hit.id], selectedHits: [hit],
            sourceHitCount: 1, selectionSource: .canonicalSnapshot
        )

        store.runAnalysis(selectedHitsSnapshot: snapshot)
        await waitUntil { !store.isAnalyzing && store.renderedImageData != nil }

        #expect(store.parsedDataset?.channels.count == 3)
        #expect(store.activeChannel?.sourceLabel == "HeightRetrace", "must default to Height per the channel resolution policy")

        let datasetBeforeToggles = store.parsedDataset

        store.updateSurfaceLevel(.plane)
        await waitUntil { store.renderedImageData != nil }
        #expect(store.processingConfiguration.surfaceLevel == .plane)
        #expect(store.parsedDataset?.sourceRef == datasetBeforeToggles?.sourceRef,
                "toggling Plane Level must not trigger a re-parse of the source dataset")

        store.updateLineFlattenOrder(.order1)
        await waitUntil { store.renderedImageData != nil }
        #expect(store.processingConfiguration.lineFlattenOrder == .order1)

        store.updateZeroReference(.mean)
        await waitUntil { store.renderedImageData != nil }
        #expect(store.processingConfiguration.zeroReference == .mean)

        // The underlying canonical dataset must be byte-identical (same object contents) across
        // every processing toggle — none of these calls re-read the file.
        #expect(store.parsedDataset == datasetBeforeToggles)
    }

    @MainActor
    @Test(
        "AFM pack round-trip restores channel/config/display state and rerenders without re-ingesting"
    )
    func packRoundTrip() async throws {
        let url = try writeScan()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = AFMWorkspaceStore(workflowID: "afm")
        let vault = AnalysisVault()
        store.vault = vault
        store.lastLibraryRootPath = "/tmp/afm-pack-test-library"

        let hit = WorkflowMeasurementSearchHit(
            sidecarPath: "\(url.path).spinlab.json", measurementFilePath: url.path, sourceFilePath: url.path,
            workflowID: "afm", workflowDisplayName: "AFM", workflowCanonicalID: "afm",
            batchID: "B1", sampleKey: "B1|b|STO|001", sampleSubstrate: "STO",
            conditions: [:], channels: [], appliedAt: .distantPast
        )
        let snapshot = WorkbenchSelectedHitsSnapshot(
            workflowID: "afm", queryText: "", selectedIDs: [hit.id], selectedHits: [hit],
            sourceHitCount: 1, selectionSource: .canonicalSnapshot
        )
        store.runAnalysis(selectedHitsSnapshot: snapshot)
        await waitUntil { !store.isAnalyzing && store.renderedImageData != nil }
        store.updateSurfaceLevel(.plane)
        store.updateLineFlattenOrder(.order1)
        store.updateScaleBar(AFMScaleBarSetting(mode: .manual, manualLengthMicrometers: 2))
        let config = store.buildPackConfig()
        let result = store.buildPackResult()
        #expect(result.canonicalDataset != nil, "pack result must carry the ingestion result so restore never re-parses the source file")

        let pack = AnalysisPack(
            label: "test", workflowID: "afm", filePaths: [url.path], sampleKeys: [hit.sampleKey],
            sourceFingerprint: "fp",
            config: try JSONEncoder().encode(config),
            result: try JSONEncoder().encode(result)
        )

        let restoredStore = AFMWorkspaceStore(workflowID: "afm")
        restoredStore.vault = vault
        restoredStore.restoreFromPack(
            config: config, result: result, pack: pack,
            restoreSearchState: { _, _ in },
            seedSelection: { _, _ in }
        )
        // Both stores draw their latest settings asynchronously.
        await waitUntil { !restoredStore.isAnalyzing && restoredStore.renderedImageData != nil && restoredStore.renderedImageData == store.renderedImageData }

        #expect(restoredStore.processingConfiguration.lineFlattenOrder == .order1)
        #expect(restoredStore.processingConfiguration.surfaceLevel == .plane)
        #expect(restoredStore.scaleBar == AFMScaleBarSetting(mode: .manual, manualLengthMicrometers: 2))
        #expect(restoredStore.renderedImageData == store.renderedImageData, "restored render must match the saved render byte-for-byte")
        #expect(restoredStore.processingConfiguration.activeChannelID == config.packState.processingConfiguration.activeChannelID)
        #expect(restoredStore.parsedDataset?.channels.count == 3)
        #expect(restoredStore.packRestoreErrorMessage == nil)
    }

    @MainActor
    @Test(
        "AFM Save to Library succeeds after analysis and writes a real chart artifact"
    )
    func saveToLibrarySucceeds() async throws {
        let url = try writeScan()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let libDir = FileManager.default.temporaryDirectory.appendingPathComponent("afm-save-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: libDir) }

        let store = AFMWorkspaceStore(workflowID: "afm")
        store.lastLibraryRootPath = libDir.path

        let hit = WorkflowMeasurementSearchHit(
            sidecarPath: "\(url.path).spinlab.json", measurementFilePath: url.path, sourceFilePath: url.path,
            workflowID: "afm", workflowDisplayName: "AFM", workflowCanonicalID: "afm",
            batchID: "B1", sampleKey: "B1|b|STO|001", sampleSubstrate: "STO",
            conditions: [:], channels: [], appliedAt: .distantPast
        )
        let snapshot = WorkbenchSelectedHitsSnapshot(
            workflowID: "afm", queryText: "", selectedIDs: [hit.id], selectedHits: [hit],
            sourceHitCount: 1, selectionSource: .canonicalSnapshot
        )
        store.runAnalysis(selectedHitsSnapshot: snapshot)
        await waitUntil { !store.isAnalyzing && store.renderedImageData != nil }

        guard store.renderedImageData != nil else {
            Issue.record("AFM analysis produced no image — cannot test save")
            return
        }

        store.persistToLibrary()
        await waitUntil(polls: 3_000) { store.persistenceOutcome != nil }

        guard case .success = store.persistenceOutcome else {
            Issue.record("Expected .success; got \(String(describing: store.persistenceOutcome))")
            return
        }
        #expect(store.saveMessage == "Saved to Library.")

        let writtenFiles = (try? FileManager.default.subpathsOfDirectory(atPath: libDir.path)) ?? []
        #expect(writtenFiles.contains { $0.hasSuffix(".png") }, "Save must write a real chart PNG artifact to the library root")
    }

    @Test("legacy/missing AFM pack fields decode to V1 defaults")
    func legacyPackFieldsDecodeToDefaults() throws {
        let legacyJSON = """
        { "packState": { "schemaVersion": 1 }, "displayState": {} }
        """
        let config = try JSONDecoder().decode(AFMPackConfig.self, from: Data(legacyJSON.utf8))
        #expect(config.packState.processingConfiguration.activeChannelID.isEmpty)
        #expect(config.packState.processingConfiguration.surfaceLevel == .off)
        #expect(config.packState.processingConfiguration.lineFlattenOrder == .off)
        #expect(config.packState.processingConfiguration.zeroReference == .none)
        #expect(config.selectedSearchResultIDs.isEmpty)

        let emptyResultJSON = "{}"
        let result = try JSONDecoder().decode(AFMPackResult.self, from: Data(emptyResultJSON.utf8))
        #expect(result.canonicalDataset == nil)
    }
}
