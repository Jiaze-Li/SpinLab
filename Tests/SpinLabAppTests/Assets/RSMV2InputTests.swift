import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Regression tests for #486: RSM search and loading on standard (V2) Libraries.
@Suite("RSM V2 input registration and loading")
struct RSMV2InputTests {
    private static let sampleRSM = """
    # synthetic RSM HL scan (K = 0 fixed)
    H     K     L     Detector
    -1.0  0.0   1.0   100.0
     0.0  0.0   1.0   200.0
    -1.0  0.0   2.0   150.0
     0.0  0.0   2.0   300.0
    """

    @Test("Confirmed RSM V2 dataset is returned by Workbench search and unconfirmed one is excluded")
    func v2SearchMatchesConfirmedRSMOnly() throws {
        let env = try WP3CatalogTests.makeEnv()
        defer { try? FileManager.default.removeItem(at: env.s.root) }

        let confirmed = try WP3CatalogTests.store(
            env,
            uid: env.s.uidA,
            name: "sample_hl_rsm.txt",
            bytes: Data(Self.sampleRSM.utf8),
            workflow: "rsm",
            channels: nil,
            conditions: [:]
        )
        _ = try WP3CatalogTests.store(
            env,
            uid: env.s.uidB,
            name: "unknown_hl_rsm.txt",
            bytes: Data(Self.sampleRSM.utf8),
            workflow: nil,
            channels: nil,
            conditions: [:]
        )

        let hits = try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: env.s.root,
            libraryAccess: LibraryStore(),
            textTokens: ["rsm"],
            numericTerms: [],
            displayNameByID: [:]
        )

        #expect(hits.count == 1)
        let hit = try #require(hits.first)
        #expect(hit.workflowID == WorkflowKey.rsm.rawValue)
        #expect(hit.channels.isEmpty)
        #expect(hit.measurementFilePath.isEmpty)
        guard case let .datasetV2(datasetID, sourceID, sampleUID, originalFileName, _) = hit.inputRef else {
            Issue.record("Expected .datasetV2 inputRef, got \(String(describing: hit.inputRef))")
            return
        }
        #expect(datasetID == confirmed.datasetIDs[0])
        #expect(sourceID == confirmed.sourceID)
        #expect(sampleUID == env.s.uidA)
        #expect(originalFileName == "sample_hl_rsm.txt")
    }

    @Test("RSMFigureInput.load reads a confirmed V2 RSM dataset and rejects non-RSM workflow")
    func loadMeasurementV2AndRejectsOtherWorkflow() throws {
        let env = try WP3CatalogTests.makeEnv()
        defer { try? FileManager.default.removeItem(at: env.s.root) }

        let rsm = try WP3CatalogTests.store(
            env,
            uid: env.s.uidA,
            name: "scan_hl.txt",
            bytes: Data(Self.sampleRSM.utf8),
            workflow: "rsm",
            channels: nil,
            conditions: [:]
        )
        let ahe = try WP3CatalogTests.store(
            env,
            uid: env.s.uidB,
            name: "other_ahe.dat",
            bytes: WP3CatalogTests.ahe(),
            workflow: "ahe",
            channels: ["ch1"],
            conditions: [:]
        )

        let rsmRef = WorkbenchInputRef.datasetV2(
            datasetID: rsm.datasetIDs[0],
            sourceID: rsm.sourceID,
            sampleUID: env.s.uidA,
            originalFileName: "scan_hl.txt",
            channelIDs: []
        )
        let loaded = try RSMFigureInput.load(
            inputRef: rsmRef,
            filePath: "",
            libraryRootPath: env.s.root.path
        )
        #expect(loaded.warnings.isEmpty)
        #expect(loaded.capture?.datasetID == rsm.datasetIDs[0])
        #expect(loaded.capture?.sampleUID == env.s.uidA)
        #expect(loaded.measurement.format == .rsmText)
        #expect(loaded.measurement.rowCount == 4)
        let dataset = RSMDataParser.interpret(loaded.measurement, title: "HL", sourceRef: rsmRef.stableID)
        #expect(dataset.points.count == 4)
        #expect(dataset.points[0].detector == 100.0)
        #expect(dataset.points[3].detector == 300.0)

        let aheRef = WorkbenchInputRef.datasetV2(
            datasetID: ahe.datasetIDs[0],
            sourceID: ahe.sourceID,
            sampleUID: env.s.uidB,
            originalFileName: "other_ahe.dat",
            channelIDs: ["ch1"]
        )
        #expect(throws: LibraryAssetError.self) {
            _ = try RSMFigureInput.load(
                inputRef: aheRef,
                filePath: "",
                libraryRootPath: env.s.root.path
            )
        }
    }

    @Test("RSMWorkspaceStore analyzes a V2 search hit into a rendered PNG")
    @MainActor
    func storeAnalyzesV2Hit() async throws {
        let env = try WP3CatalogTests.makeEnv()
        defer { try? FileManager.default.removeItem(at: env.s.root) }

        _ = try WP3CatalogTests.store(
            env,
            uid: env.s.uidA,
            name: "sample_hl_rsm.txt",
            bytes: Data(Self.sampleRSM.utf8),
            workflow: "rsm",
            channels: nil,
            conditions: [:]
        )

        let hits = try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: env.s.root,
            libraryAccess: LibraryStore(),
            textTokens: ["rsm"],
            numericTerms: [],
            displayNameByID: [:]
        )
        let hit = try #require(hits.first)
        let ref = try #require(hit.inputRef)

        let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        store.lastLibraryRootPath = env.s.root.path
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            workflowID: WorkflowKey.rsm.rawValue,
            queryText: "rsm",
            selectedIDs: [hit.id],
            selectedHits: [hit],
            sourceHitCount: 1,
            selectionSource: .canonicalSnapshot
        ))

        for _ in 0..<200 where store.isAnalyzing {
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(!store.isAnalyzing)
        #expect(store.renderedImageData != nil)
        #expect(store.renderedImageData?.isEmpty == false)
        #expect(store.cachedInputFiles == [ref.stableID])
        #expect(store.parsedDataset?.points.count == 4)
    }
}
