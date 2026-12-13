import Foundation
import Observation
import SpinLabDomain

/// Task 11 P5b: what a 3ω run on standard (V2) Datasets keeps besides its sweeps. The Workbench store owns
/// one; the logic that fills it lives in the `ThreeOmegaStandardRun+*` files as extensions of the store.
@MainActor
@Observable
final class ThreeOmegaStandardRun {
    /// The harmonic n analysed besides 1ω (2 or higher). α/β scaling assumes 3; another one is computed with a warning.
    var harmonic = 3
    /// Test seam: how a standard Dataset is read. Default: the Library's single input seam.
    @ObservationIgnored var resolverFactory: ((String) -> IngestThreeOmegaSelectionsUseCase.StandardResolver)?
    /// The device dimensions the run's α/β uses, from the Sample's device table. Kept here, not in the
    /// typed Transport Geometry fields, so a later run on version 1 files starts from what the user typed (#403).
    var shownGeometry: ThreeOmegaGeometry?
    /// The device α/β is for when the run covers several (`ThreeOmegaStandardScalingPlan.DeviceChoice.key`);
    /// nil or a device the run does not have = the first device.
    var focusedDevice: String?
    /// The last complete device dimensions a run used, offered once for a device that has none (`reusableDimensions`).
    struct UsedDimensions: Equatable {
        let deviceKey: String
        let deviceName: String
        let geometry: ThreeOmegaGeometry
    }
    var lastUsedDimensions: UsedDimensions?
    /// The selection of the last run, so a changed harmonic can analyse it again.
    @ObservationIgnored var lastAnalyzedHits: [WorkflowMeasurementSearchHit] = []
    /// Which device the chosen RT is for (`chooseRT`), so a run on another device drops it.
    enum RTBinding: Equatable { case forNextRun, device(String?) }
    @ObservationIgnored var rtBinding: RTBinding = .forNextRun
    /// A run has started and its sweeps are not in yet.
    @ObservationIgnored var sweepsPending = false
    /// Why the RT curve was not bound by itself (shown beside the RT control).
    var notice: String?
    var geometryEditMessage: String?
    /// Counts changes that outdate an offered Sample Result value.
    var candidateEpoch: Int = 0
    var resultAssignmentMessage: String?
    /// Identity of the current Scaling Law computation; a value offered for a Result is bound to it.
    var scalingRunToken: UInt64 = 0
    /// The Plot the user explicitly opened from the Library; dropped when the data it was made from changes.
    var openedFormalPlotTarget: FormalPlotReplaceTarget?
    var isSavingFormalPlot = false
    @ObservationIgnored var pendingFormalPlotSave: (fingerprint: String, operationID: String)?
    /// RT choice restored from a stored Plot: the Dataset it declared (used without asking again).
    var restoredRTDatasetID: String?

    init() {
        // Stored formal Plots of this workflow are drawn here, so shared Plot code does not name the workflow.
        XYCurvesPlotCodec.storedRenderers[ThreeOmegaWorkspaceStore.formalWorkflowID] = { stored, defaults in
            try ThreeOmegaWorkspaceStore.renderStored(stored, styleDefaults: defaults)
        }
    }

    func scalingComputed() {
        scalingRunToken &+= 1
        candidateEpoch &+= 1
    }
}
