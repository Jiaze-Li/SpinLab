import Foundation
import SpinLabDomain

// MARK: - The Library's way to each workflow's automatic-plot preset (`AutoPlotPresetStore`), and AFM's names

typealias AFMAutoPlotPresetLoad = AutoPlotPresetLoad<AFMAutoPlotPreset>

extension LibraryAssetService {
    static func autoPlotPresetRelativePath(workflowID: String) -> String {
        "_spinlab/\(WorkflowKey.normalized(workflowID))_auto_plot_preset.json"
    }

    var autoPlotPresets: AutoPlotPresetStore { AutoPlotPresetStore(service: self) }

    @discardableResult
    func applyAutoPlotPreset<P: AutoPlotPresetContent>(_ preset: P, rootURL: URL) throws -> P {
        try autoPlotPresets.applyAutoPlotPreset(preset, rootURL: rootURL)
    }

    func autoPlotGuard(_ context: AutoPlotTaskContext) -> () throws -> Void { autoPlotPresets.autoPlotGuard(context) }

    func currentAutoPlotPreset(rootURL: URL) throws -> (load: AFMAutoPlotPresetLoad, sessionID: String) {
        try autoPlotPresets.currentAutoPlotPreset(AFMAutoPlotPreset.self, rootURL: rootURL)
    }

    @discardableResult
    func setAutoPlotEnabled(_ enabled: Bool, rootURL: URL) throws -> AFMAutoPlotPreset {
        try autoPlotPresets.setAutoPlotEnabled(enabled, for: AFMAutoPlotPreset.self, rootURL: rootURL)
    }

    func beginAutoPlotRun(rootURL: URL) throws -> (context: AutoPlotTaskContext, preset: AFMAutoPlotPreset)? {
        try autoPlotPresets.beginAutoPlotRun(AFMAutoPlotPreset.self, rootURL: rootURL)
    }
}
