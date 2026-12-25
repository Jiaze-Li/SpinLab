import SwiftUI

/// Each workflow's Controls adapter, which also names its Plot Mode; exhaustive, see specs/06_WORKBENCH_CONTROLS_UI.md.
extension WorkbenchWorkflowKind {
    /// The workflow's Controls Surface descriptor, built by its adapter. Exhaustive: a new
    /// workflow must supply an adapter here or it does not compile, and the only thing an
    /// adapter can return is a descriptor for the shared Surface, whose Plot adapter case is
    /// the workflow's Plot Mode (AC7).
    @MainActor
    func controlsDescriptor(
        appState: any WorkbenchAppContext,
        globalPlotDefaults: Binding<[String: String]>
    ) -> WorkbenchControlsDescriptor {
        let workbench = appState.workbench
        switch self {
        case .ahe: return workbench.aheWorkspace.controlsDescriptor(appState: appState, globalPlotDefaults: globalPlotDefaults)
        case .iv: return workbench.ivWorkspace.controlsDescriptor(appState: appState, globalPlotDefaults: globalPlotDefaults)
        case .rt: return workbench.rtWorkspace.controlsDescriptor(appState: appState, globalPlotDefaults: globalPlotDefaults)
        case .xyRotation: return workbench.xyRotationWorkspace.controlsDescriptor(appState: appState, globalPlotDefaults: globalPlotDefaults)
        case .threeOmega: return workbench.threeOmegaWorkspace.controlsDescriptor(appState: appState, globalPlotDefaults: globalPlotDefaults)
        case .rsm: return workbench.rsmWorkspace.controlsDescriptor(appState: appState, globalPlotDefaults: globalPlotDefaults)
        case .afm: return workbench.afmWorkspace.controlsDescriptor(appState: appState, globalPlotDefaults: globalPlotDefaults)
        }
    }
}
