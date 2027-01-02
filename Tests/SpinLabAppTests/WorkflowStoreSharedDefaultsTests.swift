import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("Workflow Store Shared Defaults")
struct WorkflowStoreSharedDefaultsTests {

    private func makeSearchHit(
        id: String = "hit-1",
        workflowID: String,
        sampleKey: String = "PN31|b|STO|111"
    ) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            fileHitID: "/tmp/\(id).spinlab.json",
            measurementFilePath: "/tmp/\(id).dat",
            sourceFilePath: "/tmp/\(id).dat",
            workflowID: workflowID,
            workflowDisplayName: workflowID.uppercased(),
            workflowCanonicalID: workflowID,
            batchID: "PN31",
            sampleKey: sampleKey,
            sampleSubstrate: "STO111",
            conditions: ["temperature": "80K"],
            channels: ["ch1"],
            appliedAt: .distantPast
        )
    }

    private func makeRunTrace(workflowID: String) -> WorkbenchRunTraceProjection {
        WorkbenchRunTraceProjection(
            runID: "run-1",
            workflowID: workflowID,
            inputFiles: ["/tmp/a.dat"],
            axisMapping: WorkbenchAxisMapping(xField: "I", yField: "V"),
            semanticParams: [:],
            outputImagePath: "plots/a.png",
            generatedAt: .distantPast
        )
    }

    private func makeSweep(standardInput: ThreeOmegaStandardInput?) -> ThreeOmegaFieldSweepResult {
        ThreeOmegaFieldSweepResult(
            temperatureK: 5.0,
            device: "0deg",
            sampleMetadata: nil,
            sampleID: "sample-a",
            sourceFilePath: "/tmp/a.lvm",
            standardInput: standardInput,
            hField: [-1, 0, 1],
            r1omega: [-1, 0, 1],
            r3omega: [0, 0, 0],
            iRms: 1e-3,
            rahe1omega: 1.0,
            rahe1omegaWA: 1.0,
            hc1omega: nil,
            hc3omega: nil,
            v3omegaWindow: 2e-5,
            v3omegaFit: 2e-5
        )
    }

    @MainActor
    private func packSupportedValue(of store: any AnalysisPackProviding) -> Bool {
        store.packSupported
    }

    @Test("packSupported defaults true on AHE/RT without capture and keeps 3ω override")
    @MainActor
    func packSupportedDispatch() {
        let ahe = AHEWorkspaceStore(workflowID: WorkflowKey.ahe.rawValue)
        let rt = RTWorkspaceStore(workflowID: WorkflowKey.rt.rawValue)
        let threeOmega = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)

        #expect(packSupportedValue(of: ahe) == true)
        #expect(packSupportedValue(of: rt) == true)
        #expect(packSupportedValue(of: threeOmega) == true)

        threeOmega.ingestionResult = ThreeOmegaIngestionResult(
            fieldSweeps: [
                makeSweep(
                    standardInput: ThreeOmegaStandardInput(
                        datasetID: "ds-1",
                        revision: 1,
                        sourceID: "src-1",
                        sampleUID: "uid-1",
                        harmonic: 3,
                        device: "0deg",
                        concerns: []
                    )
                )
            ],
            rtResult: nil,
            device: "0deg",
            warnings: []
        )
        #expect(packSupportedValue(of: threeOmega) == false)
    }

    @Test("cancelInflightWork cancels task and clears isAnalyzing on IV, RT, XYRotation")
    @MainActor
    func cancelInflightWorkSharedDefault() {
        let iv = IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue)
        let rt = RTWorkspaceStore(workflowID: WorkflowKey.rt.rawValue)
        let xy = XYRotationWorkspaceStore(workflowID: WorkflowKey.xyRotation.rawValue)

        let ivTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        let rtTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        let xyTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }

        iv.analysisTask = ivTask; iv.isAnalyzing = true
        rt.analysisTask = rtTask; rt.isAnalyzing = true
        xy.analysisTask = xyTask; xy.isAnalyzing = true

        iv.cancelInflightWork()
        rt.cancelInflightWork()
        xy.cancelInflightWork()

        #expect(ivTask.isCancelled && iv.analysisTask == nil && !iv.isAnalyzing)
        #expect(rtTask.isCancelled && rt.analysisTask == nil && !rt.isAnalyzing)
        #expect(xyTask.isCancelled && xy.analysisTask == nil && !xy.isAnalyzing)
    }

    @Test("hasAnalysisResult and autoPackLabel derive from ingestionResult on IV, XYRotation, 3ω")
    @MainActor
    func ingestionResultDefaults() {
        let iv = IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue)
        let xy = XYRotationWorkspaceStore(workflowID: WorkflowKey.xyRotation.rawValue)
        let threeOmega = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)

        iv.cachedSearchResults = [makeSearchHit(workflowID: WorkflowKey.iv.rawValue)]
        xy.cachedSearchResults = [makeSearchHit(workflowID: WorkflowKey.xyRotation.rawValue)]
        threeOmega.cachedSearchResults = [makeSearchHit(workflowID: WorkflowKey.threeOmega.rawValue)]

        #expect(!iv.hasAnalysisResult)
        #expect(!xy.hasAnalysisResult)
        #expect(!threeOmega.hasAnalysisResult)

        iv.ingestionResult = IVIngestionResult(device: "45deg")
        xy.ingestionResult = XYRotationIngestionResult(device: "90deg")
        threeOmega.ingestionResult = ThreeOmegaIngestionResult(
            fieldSweeps: [],
            rtResult: nil,
            device: "0deg",
            warnings: []
        )

        #expect(iv.hasAnalysisResult && iv.autoPackLabel() == "PN31 b STO111 45deg")
        #expect(xy.hasAnalysisResult && xy.autoPackLabel() == "PN31 b STO111 90deg")
        #expect(threeOmega.hasAnalysisResult && threeOmega.autoPackLabel() == "PN31 b STO111 0deg")
    }

    @Test("clearPlot resets state on IV and XYRotation")
    @MainActor
    func clearPlotSharedDefault() {
        let iv = IVWorkspaceStore(workflowID: WorkflowKey.iv.rawValue)
        let xy = XYRotationWorkspaceStore(workflowID: WorkflowKey.xyRotation.rawValue)

        let ivTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        iv.analysisTask = ivTask
        iv.ingestionResult = IVIngestionResult(device: "45deg")
        iv.currentRunTrace = makeRunTrace(workflowID: "iv")
        iv.isAnalyzing = true
        iv.analysisMessage = "running"
        iv.saveMessage = "saved"
        iv._titleTokens = ["sample": "PN31"]
        iv.appendWarning(source: "Test", message: "warn")
        iv.activePackID = UUID()
        iv.cachedSampleKeys = ["PN31"]
        iv.cachedInputFiles = ["/tmp/a.dat"]

        let xyTask = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        xy.analysisTask = xyTask
        xy.ingestionResult = XYRotationIngestionResult(device: "90deg")
        xy.currentRunTrace = makeRunTrace(workflowID: "xy")
        xy.isAnalyzing = true
        xy.analysisMessage = "running"
        xy.saveMessage = "saved"
        xy._titleTokens = ["sample": "PN31"]
        xy.appendWarning(source: "Test", message: "warn")
        xy.activePackID = UUID()
        xy.cachedSampleKeys = ["PN31"]
        xy.cachedInputFiles = ["/tmp/b.dat"]

        iv.clearPlot()
        xy.clearPlot()

        #expect(ivTask.isCancelled && iv.analysisTask == nil && iv.ingestionResult == nil)
        #expect(iv.currentRunTrace == nil && !iv.isAnalyzing && iv.analysisMessage == nil && iv.saveMessage == nil)
        #expect(iv._titleTokens.isEmpty && iv.warningLog.isEmpty && iv.activePackID == nil)
        #expect(iv.cachedSampleKeys.isEmpty && iv.cachedInputFiles.isEmpty)

        #expect(xyTask.isCancelled && xy.analysisTask == nil && xy.ingestionResult == nil)
        #expect(xy.currentRunTrace == nil && !xy.isAnalyzing && xy.analysisMessage == nil && xy.saveMessage == nil)
        #expect(xy._titleTokens.isEmpty && xy.warningLog.isEmpty && xy.activePackID == nil)
        #expect(xy.cachedSampleKeys.isEmpty && xy.cachedInputFiles.isEmpty)
    }

    @Test("togglePointLabelVisibility toggles visibility through tabs on RT and 3ω")
    @MainActor
    func togglePointLabelVisibilitySharedDefault() {
        let rt = RTWorkspaceStore(workflowID: WorkflowKey.rt.rawValue)
        let threeOmega = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)

        rt.togglePointLabelVisibility(sampleID: "s1", pointIndex: 2)
        threeOmega.togglePointLabelVisibility(sampleID: "s1", pointIndex: 3)

        #expect(rt.tabs.activeState.pointTags.hiddenPointLabelIndicesBySeries["s1"] == [2])
        #expect(threeOmega.tabs.activeState.pointTags.hiddenPointLabelIndicesBySeries["s1"] == [3])

        rt.togglePointLabelVisibility(sampleID: "s1", pointIndex: 2)
        threeOmega.togglePointLabelVisibility(sampleID: "s1", pointIndex: 3)

        #expect(rt.tabs.activeState.pointTags.hiddenPointLabelIndicesBySeries["s1"] == nil)
        #expect(threeOmega.tabs.activeState.pointTags.hiddenPointLabelIndicesBySeries["s1"] == nil)
    }
}
