import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// V5.3.8 — Canonical workflow-identity boundary.
///
/// `WorkbenchFeatureStore.workflowKind(for:)` is the single owner of raw workflow-id
/// classification into `WorkbenchWorkflowKind`. `WorkflowWorkspaceRegistry` (view dispatch)
/// must switch on that typed kind rather than re-deriving its own `workflowID ==` chain.
/// These tests protect that boundary: all six workflows classify correctly, unknown ids
/// fall back safely, and Registry dispatch agrees with the canonical classification.
@Suite("V5.3.8 Workflow Dispatch Identity")
struct V538WorkflowDispatchIdentityTests {
    @MainActor
    private func makeStore() -> WorkbenchFeatureStore {
        let persistence = LocalPersistenceStub(archivedRecords: [], projects: [])
        return WorkbenchFeatureStore(libraryRepository: LibraryRepository(persistence: persistence))
    }

    @MainActor
    @Test("workflowKind classifies all six concrete workflows")
    func classifiesAllSixWorkflows() {
        let wfs = makeStore()
        #expect(wfs.workflowKind(for: wfs.aheWorkspace.workflowID) == .ahe)
        #expect(wfs.workflowKind(for: wfs.threeOmegaWorkspace.workflowID) == .threeOmega)
        #expect(wfs.workflowKind(for: wfs.xyRotationWorkspace.workflowID) == .xyRotation)
        #expect(wfs.workflowKind(for: wfs.ivWorkspace.workflowID) == .iv)
        #expect(wfs.workflowKind(for: wfs.rsmWorkspace.workflowID) == .rsm)
        #expect(wfs.workflowKind(for: wfs.rtWorkspace.workflowID) == .rt)
    }

    @MainActor
    @Test("workflowKind returns nil for unknown/invalid raw ids")
    func unknownIDClassifiesToNil() {
        let wfs = makeStore()
        #expect(wfs.workflowKind(for: "not-a-real-workflow") == nil)
        #expect(wfs.workflowKind(for: "") == nil)
    }

    @MainActor
    @Test("Every workflow id except MR has a page of its own, and the store of that page")
    func kindsComeFromWorkflowKeys() {
        let wfs = makeStore()
        let stores: [WorkflowKey: AnyObject] = [
            .ahe: wfs.aheWorkspace, .iv: wfs.ivWorkspace, .threeOmega: wfs.threeOmegaWorkspace, .rt: wfs.rtWorkspace,
            .xyRotation: wfs.xyRotationWorkspace, .rsm: wfs.rsmWorkspace, .afm: wfs.afmWorkspace,
        ]
        for key in WorkflowKey.allCases {
            #expect(wfs.workspace(for: key.rawValue) === stores[key])
        }
        #expect(stores.count == WorkbenchWorkflowKind.allCases.count)
        #expect(Set(WorkflowKey.allCases.compactMap(WorkbenchWorkflowKind.init)) == Set(WorkbenchWorkflowKind.allCases))
    }

    @Test("Workflow ids are compared without regard to case, and a missing id matches nothing")
    func comparesIDsInOnePlace() {
        #expect(WorkflowKey.rt.matches("rt") && WorkflowKey.rt.matches("RT") && WorkflowKey.ahe.matches("AHE"))
        #expect(!WorkflowKey.rt.matches("ahe") && !WorkflowKey.rt.matches(nil) && !WorkflowKey.isSame(nil, nil))
        #expect(!WorkflowKey.rt.matches(" rt "))
    }

    /// Ids written into stored Plots, chart manifests and presets.
    @Test("Stored workflow id spellings stay as they are")
    func storedSpellings() {
        #expect(WorkflowKey.allCases.map(\.rawValue) == ["MR", "ahe", "IV", "3w", "RT", "XY", "rsm", "afm"])
        #expect(AHEPlotComputation.chartWorkflowID == "AHE")
        #expect(RTPlotRenderer.formalWorkflowID == "rt")
        #expect(ThreeOmegaWorkspaceStore.formalWorkflowID == "3w")
        #expect(ThreeOmegaAutoPlotPreset.workflowID == "3w" && AFMAutoPlotPreset.workflowID == "afm")
        #expect(LibraryAssetService.autoPlotPresetRelativePath(workflowID: "AFM") == "_spinlab/afm_auto_plot_preset.json")
    }

}
