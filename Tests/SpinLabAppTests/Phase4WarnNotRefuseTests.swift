import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

private let hkScan2x2 = """
H     K     L     Intensity
-1.0  0.0   1.0   11.0
 1.0  0.0   1.0   22.0
-1.0  1.0   1.0   33.0
 1.0  1.0   1.0   44.0
"""

private let hlScan3x3 = """
# RSM scan, HL plane, K=0 fixed
H        K        L        Detector
-1.0     0.0      1.0      100.0
 0.0     0.0      1.0      200.0
 1.0     0.0      1.0      150.0
-1.0     0.0      1.5      110.0
 0.0     0.0      1.5      250.0
 1.0     0.0      1.5      180.0
-1.0     0.0      2.0       90.0
 0.0     0.0      2.0      300.0
 1.0     0.0      2.0      120.0
"""

/// Workbench Phase 4 (#481): the other Workbenches warn instead of refusing and keep the user's last choices.
@Suite("Phase 4: other Workbenches warn, keep last choices", .serialized)
struct Phase4WarnNotRefuseTests {

    // MARK: IV channel mapping

    @Test("IV: no pick follows the detected component; a pick is kept and a differing detection is only warned about")
    func ivChannelPolicy() {
        let auto = IVChannelMappingPolicy.resolve(channel: "ch1", chosen: nil, detected: .y)
        #expect(auto == .init(component: .y, warning: nil))
        let same = IVChannelMappingPolicy.resolve(channel: "ch1", chosen: .x, detected: .x)
        #expect(same == .init(component: .x, warning: nil))
        let differs = IVChannelMappingPolicy.resolve(channel: "ch2", chosen: .x, detected: .y)
        #expect(differs.component == .x)
        #expect(differs.warning?.contains("ch2 keeps your choice X") == true)
    }

    @MainActor
    @Test("IV: a picked component is a user choice; restoring or auto-filling is not")
    func ivChoiceFlag() {
        let store = IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue)
        #expect(!store.ch1ComponentChosen && !store.ch2ComponentChosen)
        store.chooseCh1Component(.y)
        #expect(store.ch1Component == .y && store.ch1ComponentChosen && !store.ch2ComponentChosen)
        store.chooseCh2Component(.y)
        #expect(store.ch2ComponentChosen)
    }

    // MARK: RSM

    private func hit(_ path: String, sample: String) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: path + ".spinlab.json", measurementFilePath: path, sourceFilePath: path,
            workflowID: "rsm", workflowDisplayName: "RSM", workflowCanonicalID: "rsm", batchID: "PN31",
            sampleKey: sample, sampleSubstrate: "STO111", conditions: [:], channels: [], appliedAt: .distantPast
        )
    }

    private func snapshot(_ hits: [WorkflowMeasurementSearchHit]) -> WorkbenchSelectedHitsSnapshot {
        WorkbenchSelectedHitsSnapshot(
            workflowID: .rsm, queryText: "", selectedIDs: Set(hits.map(\.id)), selectedHits: hits,
            sourceHitCount: hits.count, selectionSource: .canonicalSnapshot
        )
    }

    @MainActor
    private func run(_ store: RSMWorkspaceStore, _ hits: [WorkflowMeasurementSearchHit]) async {
        store.runAnalysis(selectedHitsSnapshot: snapshot(hits))
        for _ in 0..<1200 {
            if !store.isAnalyzing { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor
    @Test("RSM: a view the scan cannot show is drawn in the recommended view with a warning, and the choice stays for the next scan")
    func rsmViewChoiceStays() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "p4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let hk = dir.appending(path: "hk.dat"), hl = dir.appending(path: "hl.dat")
        try hkScan2x2.write(to: hk, atomically: true, encoding: .utf8)
        try hlScan3x3.write(to: hl, atomically: true, encoding: .utf8)

        let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        store.activeView = .hl
        #expect(store.chosenView == .hl)

        await run(store, [hit(hk.path, sample: "S1")])
        #expect(store.renderedImageData != nil)
        #expect(store.activeView == .hk, "the drawn view is shown")
        #expect(store.chosenView == .hl, "the user's choice is not overwritten")
        #expect(store.warningLog.entries.contains { $0.source == "RSM" && $0.message.contains("HL choice stays") })
        // Run trace and Analysis Pack record and label the view actually drawn, not the choice.
        #expect(store.buildRunTrace()?.semanticParams["view"] == RSMView.hk.rawValue)
        #expect(store.buildRunTrace()?.axisMapping.xField == RSMView.hk.xLabel)
        #expect(store.buildPackConfig().packState.activeView == .hk)
        // The warning is recorded with the run trace (one shared path: WorkbenchWarningLog.recorded).
        let recorded = try #require(store.buildRunTrace()?.semanticParams[WorkbenchWarningLog.recordedParamKey])
        #expect(recorded.contains("HL choice stays"))

        await run(store, [hit(hl.path, sample: "S2")])
        #expect(store.activeView == .hl, "the next scan that allows HL is drawn in HL again")
        #expect(store.chosenView == .hl)
    }

    @MainActor
    @Test("RSM: several selected files give one figure each; paging draws each file with the shared settings")
    func rsmFigurePerFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "p4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appending(path: "a.dat"), b = dir.appending(path: "b.dat"), bad = dir.appending(path: "bad.dat")
        try hlScan3x3.write(to: a, atomically: true, encoding: .utf8)
        try hkScan2x2.write(to: b, atomically: true, encoding: .utf8)
        try "not a scan".write(to: bad, atomically: true, encoding: .utf8)

        let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        let first = hit(a.path, sample: "S1"), second = hit(b.path, sample: "S2")
        await run(store, [first, second, hit(bad.path, sample: "S3")])
        #expect(store.figurePageCount == 3 && store.figurePageIndex == 0)
        #expect(store.analyzedHit?.id == first.id && store.figurePageLabel.contains("a.dat"))
        #expect(store.warningLog.isEmpty)
        let firstImage = try #require(store.renderedImageData)

        store.heatmapDisplayState.titleOverride = "only a"
        store.heatmapDisplayState.colorScaleMode = .log10
        await page(store, 1)
        #expect(store.analyzedHit?.id == second.id && store.figurePageLabel.contains("b.dat"))
        #expect(store.renderedImageData != nil && store.renderedImageData != firstImage)
        #expect(store.buildRunTrace()?.inputFiles == [b.path], "only the shown file is the source")
        #expect(store.buildPackConfig().packState.sourceFileIdentity == b.path)
        #expect(store.activeChartSampleKeys == ["S2"])
        #expect(store.activeView == .hk && store.chosenView == .hl, "the second scan adapts, the choice stays")
        #expect(store.heatmapDisplayState.colorScaleMode == .log10, "shared settings follow the pages")
        #expect(store.heatmapDisplayState.titleOverride.isEmpty, "a typed title stays with its file")

        await page(store, 2)
        #expect(store.renderedImageData == nil && !store.hasAnalysisResult, "an unreadable file leaves nothing to save")
        #expect(store.analysisMessage == "RSM render failed." && !store.warningLog.isEmpty)

        await page(store, 0)
        #expect(store.activeView == .hl && store.heatmapDisplayState.titleOverride == "only a")
        #expect(store.buildRunTrace()?.inputFiles == [a.path] && store.warningLog.isEmpty)
        store.showFigurePage(-1)
        #expect(store.figurePageIndex == 0 && !store.isAnalyzing, "there is no page before the first")

        store.clearPlot()
        #expect(store.figurePageCount == 0)
    }

    @MainActor
    private func page(_ store: RSMWorkspaceStore, _ index: Int) async {
        store.showFigurePage(index)
        for _ in 0..<1200 where store.isAnalyzing { try? await Task.sleep(for: .milliseconds(25)) }
    }

    // MARK: Warnings are recorded with what is saved

    @Test("The shared record adds warnings as one entry and leaves a warning-free run untouched")
    func warningRecordHelper() {
        var log = WorkbenchWarningLog()
        #expect(log.recorded(in: ["view": "hk"]) == ["view": "hk"])
        log.append(source: "RSM", message: "a")
        log.append(source: "Channels", message: "b")
        let out = log.recorded(in: ["view": "hk"])
        #expect(out["view"] == "hk")
        #expect(out[WorkbenchWarningLog.recordedParamKey] == "RSM: a;;Channels: b")
    }

    @MainActor
    @Test("IV: a kept channel pick that differs from the detection is recorded with the run trace")
    func ivChannelWarningRecorded() throws {
        let store = IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue)
        store.cachedInputFiles = ["iv.dat"]
        let outcome = IVChannelMappingPolicy.resolve(channel: "ch1", chosen: .x, detected: .y)
        store.appendWarning(source: "Channels", message: try #require(outcome.warning))
        let recorded = try #require(store.buildRunTrace()?.semanticParams[WorkbenchWarningLog.recordedParamKey])
        #expect(recorded.contains("ch1 keeps your choice X"))
    }

    // MARK: Moving to the next sample keeps the Workbench's parameters

    @MainActor
    @Test("AHE, RT, XY Rotation and IV keep their analysis parameters when the shown result is cleared for the next sample")
    func parametersSurviveClear() {
        let ahe = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        ahe.minGapFraction = 0.2
        ahe.clearPlot(); ahe.clearResults()
        #expect(ahe.minGapFraction == 0.2)

        let rt = RTWorkspaceStore(workflowID: WorkflowKey.rt.rawValue)
        rt.minGapFraction = 0.3
        rt.clearPlot(); rt.clearResults()
        #expect(rt.minGapFraction == 0.3)

        let xy = XYRotationWorkspaceStore(workflowID: WorkflowKey.xyRotation.rawValue)
        xy.centerBaseline = true; xy.linearDetrend = true; xy.minGapFraction = 0.1
        xy.clearPlot(); xy.clearResults()
        #expect(xy.centerBaseline && xy.linearDetrend && xy.minGapFraction == 0.1)

        let iv = IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue)
        iv.chooseCh1Component(.y)
        iv.fitMode = .two
        iv.xCurrentBasis = .rms
        iv.clearPlot(); iv.clearResults()
        #expect(iv.ch1Component == .y && iv.ch1ComponentChosen && iv.fitMode == .two && iv.xCurrentBasis == .rms)
    }
}
