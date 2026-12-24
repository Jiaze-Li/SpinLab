import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// The AFM rows of the "Last Run Trace" panel: channel, processing settings, and what the instrument
/// software had already done to the source.
@Suite("AFM run trace rows")
@MainActor
struct AFMRunTraceDetailsTests {
    private static let notRecorded = "The source file does not say whether it was leveled"

    private func analyzed(_ scan: Data, libraryRootPath: String = "", in folder: URL) async throws -> AFMWorkspaceStore {
        let url = folder.appendingPathComponent("Scan.ibw")
        try scan.write(to: url)
        let hit = WorkflowMeasurementSearchHit(
            sidecarPath: "\(url.path).spinlab.json", measurementFilePath: url.path, sourceFilePath: url.path,
            workflowID: "afm", workflowDisplayName: "AFM", workflowCanonicalID: "afm",
            batchID: "B1", sampleKey: "B1|b|STO|001", sampleSubstrate: "STO",
            conditions: [:], channels: [], appliedAt: .distantPast
        )
        let store = AFMWorkspaceStore(workflowID: "afm")
        store.lastLibraryRootPath = libraryRootPath
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(selectedHits: [hit]))
        await wait { !store.isAnalyzing && store.latestCandidate != nil }
        return store
    }

    private func wait(_ predicate: () -> Bool) async {
        if await MainActorPolling.wait(polls: 4_500, interval: .milliseconds(20), until: predicate) { return }
        Issue.record("Timed out waiting for condition.")
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("afm-trace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private func rows(_ store: AFMWorkspaceStore) -> [String] {
        store.runTraceDetails.map { "\($0.label): \($0.value)" }
    }

    @Test("The rows follow the figure on screen: a processing or channel change is a new run, a display change is not")
    func rowsFollowTheFigure() async throws {
        try await withFolder { folder in
            let store = try await analyzed(IBWFixtureBuilder.asylumScan(low: -2, high: 6), in: folder)
            #expect(rows(store) == [
                "Channel: HeightRetrace", "Leveling: Off", "Line Flatten: Off", "Zero: None",
                "Instrument: Leveling in the source file: Flatten 1",
            ])
            let firstRun = try #require(store.currentRunTrace?.runID)

            store.updateHeatmapShowColorbar(!store.heatmapDisplayState.showColorbar)
            await wait { store.latestCandidate != nil }
            #expect(store.currentRunTrace?.runID == firstRun)

            store.updateSurfaceLevel(.robustPlane)
            store.updateLineFlattenOrder(.order1)
            store.updateZeroReference(.minimum)
            await wait { store.latestCandidate != nil }
            #expect(store.currentRunTrace?.runID != firstRun)
            #expect(rows(store) == [
                "Channel: HeightRetrace", "Leveling: Robust Plane Leveling", "Line Flatten: 1", "Zero: Minimum",
                "Instrument: Leveling in the source file: Flatten 1",
            ])

            let deflection = try #require(store.parsedDataset?.channels.first { $0.sourceLabel == "DeflectionRetrace" })
            store.updateActiveChannel(deflection.id)
            await wait { store.latestCandidate != nil }
            #expect(rows(store).first == "Channel: DeflectionRetrace")
            #expect(rows(store).last == "Instrument: \(Self.notRecorded)")

            // A figure whose first render failed has no trace yet; the next figure gets one.
            store.currentRunTrace = nil
            store.updateZeroReference(.mean)
            await wait { store.latestCandidate != nil }
            #expect(rows(store).contains("Zero: Mean"))

            store.clearPlot()
            #expect(store.runTraceDetails.isEmpty)
        }
    }

    @Test("A source that the instrument left alone shows the file's own word for it")
    func instrumentDidNotLevel() async throws {
        try await withFolder { folder in
            let values: [[Float]] = (0..<16).map { y in (0..<16).map { x in Float((x * 7 + y * 13) % 11) * 1e-9 } }
            let scan = IBWFixtureBuilder.build(
                waveName: "Scan", nX: 16, nY: 16,
                channels: [.init(label: "HeightRetrace", semanticType: "Height", values: values, planefit: "None")],
                xScale: 1e-8, yScale: 1e-8
            )
            let store = try await analyzed(scan, in: folder)
            #expect(rows(store).last == "Instrument: Leveling in the source file: None")
        }
    }

    @Test("Saving keeps the rows, and the saved record does not gain the instrument's note")
    func rowsSurviveSaving() async throws {
        try await withFolder { folder in
            let library = folder.appendingPathComponent("Library")
            try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
            let store = try await analyzed(
                IBWFixtureBuilder.asylumScan(low: -2, high: 6), libraryRootPath: library.path, in: folder)
            store.updateSurfaceLevel(.plane)
            await wait { store.latestCandidate != nil }
            let before = rows(store)

            store.persistToLibrary()
            await wait { store.persistenceOutcome != nil }
            let trace = try #require(store.currentRunTrace)
            #expect(!trace.outputImagePath.isEmpty)
            #expect(rows(store) == before)
            #expect(before.contains("Leveling: Plane Leveling"))
            #expect(Set(trace.semanticParams.keys)
                == ["channelID", "channelSemanticType", "surfaceLevel", "lineFlatten", "zeroReference", "scaleBar"])
        }
    }

    @Test("Reopening an analysis shows the rows it was packed with")
    func rowsAfterRestore() async throws {
        try await withFolder { folder in
            let store = try await analyzed(IBWFixtureBuilder.asylumScan(low: -2, high: 6), in: folder)
            store.updateZeroReference(.mean)
            await wait { store.latestCandidate != nil }
            let config = store.buildPackConfig()
            let result = store.buildPackResult()
            let pack = try AnalysisPack(
                label: "test", workflowID: "afm", filePaths: store.cachedInputFiles, sampleKeys: store.cachedSampleKeys,
                sourceFingerprint: "fp", config: config, result: result
            )

            let restored = AFMWorkspaceStore(workflowID: "afm")
            restored.vault = AnalysisVault()
            restored.restoreFromPack(
                config: config, result: result, pack: pack,
                restoreSearchState: { _, _ in }, seedSelection: { _, _ in }
            )
            await wait { !restored.isAnalyzing && restored.currentRunTrace != nil }
            #expect(rows(restored) == rows(store))
            #expect(rows(restored).contains("Zero: Mean"))
        }
    }

    @Test("Other workflows add no rows")
    func otherWorkflowsAddNoRows() {
        let store = IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue)
        store.cachedInputFiles = ["iv.dat"]
        store.commitRunTrace()
        #expect(store.currentRunTrace?.semanticParams.isEmpty == false)
        #expect(store.runTraceDetails.isEmpty)
    }
}
