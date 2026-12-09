import Foundation
import Observation
import SpinLabDomain

/// Task 11 P5b: what a 3ω run on standard (V2) Datasets keeps besides its sweeps. The Workbench store owns
/// one; the logic that fills it lives in the `ThreeOmegaStandardRun+*` files as extensions of the store.
@MainActor
@Observable
final class ThreeOmegaStandardRun {
    /// The harmonic n analysed besides 1ω (2 or higher). α/β scaling exists for 3 only.
    var harmonic = 3
    /// Test seam: how a standard Dataset is read. Default: the Library's single input seam.
    @ObservationIgnored var resolverFactory: ((String) -> IngestThreeOmegaSelectionsUseCase.StandardResolver)?
    /// The device table of each Sample the run read from (nil = the Sample has none).
    var geometryBySample: [String: SampleDeviceGeometry?] = [:]
    var geometryErrors: [String: String] = [:]
    /// Device whose sweeps α/β is shown and fitted on; the first device when nil.
    var scalingDeviceKey: String?
    /// The RT curve chosen for each device (key: device name), kept while the user looks at another device.
    var rtHitByDevice: [String: WorkflowMeasurementSearchHit] = [:]
    /// Why the RT curve was not bound by itself (shown beside the RT control).
    var notice: String?
    var geometryEditMessage: String?
    /// Counts changes that outdate an offered Sample Result value.
    var candidateEpoch: Int = 0
    var resultAssignmentMessage: String?
    /// Identity of the current Scaling Law computation; a value offered for a Result is bound to it.
    var scalingRunToken: UInt64 = 0
    @ObservationIgnored var inputsTask: Task<Void, Never>?
    /// The Plot the user explicitly opened from the Library; dropped when the data it was made from changes.
    var openedFormalPlotTarget: FormalPlotReplaceTarget?
    var isSavingFormalPlot = false
    @ObservationIgnored var pendingFormalPlotSave: (fingerprint: String, operationID: String)?
    /// RT choice restored from a stored Plot: the Dataset and channel it declared (used without asking again).
    var restoredRTBinding: (datasetID: String, channelID: String)?

    init() {
        // Stored formal Plots of this workflow are drawn here, so shared Plot code does not name the workflow.
        XYCurvesPlotCodec.storedRenderers[ThreeOmegaWorkspaceStore.formalWorkflowID] = { stored, defaults in
            try ThreeOmegaWorkspaceStore.renderStored(stored, styleDefaults: defaults)
        }
    }

    func rememberRT(_ hit: WorkflowMeasurementSearchHit, device: String?) {
        if let device { rtHitByDevice[device] = hit }
    }

    func scalingComputed() {
        scalingRunToken &+= 1
        candidateEpoch &+= 1
    }
}
