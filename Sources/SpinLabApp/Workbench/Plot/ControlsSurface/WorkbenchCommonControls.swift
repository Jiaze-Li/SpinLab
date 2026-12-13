import SwiftUI

/// Everything Common needs, as plain values and closures (CS-10). It knows nothing about
/// plot modes, workflows or stores. Closures carry the adapter's re-render / flush policy.
struct WorkbenchCommonControlsModel {
    var globalPlotDefaults: Binding<[String: String]>
    /// Transparent background (shared plot defaults) changed.
    var onStyleChange: () -> Void
}

/// Transparent background — the one Common control, the same for every workflow and Plot Mode
/// (CS-8). Workbench plots draw no title, so there are no title controls (CS-9).
struct WorkbenchCommonControls: View {
    let model: WorkbenchCommonControlsModel

    var body: some View {
        WorkbenchControlFlow {
            WorkbenchControlGroup(id: "controls.common.background") {
                SharedPlotTransparentBackgroundToggle(
                    globalPlotDefaults: model.globalPlotDefaults,
                    onStyleChange: model.onStyleChange,
                    roleID: "controls.common.transparent.checkbox")
            }
            .workbenchFlowFill(false)
        }
    }
}
