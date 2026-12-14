import Foundation
import SpinLabCore

/// The 3ω automatic-plot preset (#452) as the Library sheet edits it: values from the 3ω Workbench page, stored
/// through `AutoPlotPresetStore`. Slow work (it waits on the commit lock) never runs on the main actor.
@MainActor
struct ThreeOmegaAutoPlotPresetEditor: AutoPlotPresetEditing {
    let rootURL: URL
    let service: LibraryAssetService
    let workspace: ThreeOmegaWorkspaceStore

    func load() async -> Result<AutoPlotPresetOverview?, Error> {
        let (service, rootURL) = (service, rootURL)
        return await Task.detached {
            Result {
                switch try service.autoPlotPresets.currentAutoPlotPreset(ThreeOmegaAutoPlotPreset.self, rootURL: rootURL).load {
                case .absent: return nil
                case let .loaded(preset): return AutoPlotPresetOverview(enabled: preset.enabled, summaryLines: preset.summaryLines)
                case let .unreadable(reason):
                    throw AppError.state("The saved 3ω preset cannot be used (\(reason)). Automatic plotting is off. Apply a new preset to replace it.")
                }
            }
        }.value
    }

    func draftFromWorkbench() -> AutoPlotPresetDraft? {
        let preset = workspace.autoPlotPresetDraft()
        guard let encoded = try? JSONEncoder().encode(preset) else { return nil }
        return AutoPlotPresetDraft(summaryLines: preset.summaryLines, encoded: encoded)
    }

    /// Applies a draft, keeping the given on/off state.
    func apply(_ draft: AutoPlotPresetDraft, enabled: Bool) async -> Result<AutoPlotPresetOverview, Error> {
        let (service, rootURL) = (service, rootURL)
        return await Task.detached {
            Result {
                var preset = try JSONDecoder().decode(ThreeOmegaAutoPlotPreset.self, from: draft.encoded)
                preset.enabled = enabled
                let stored = try service.applyAutoPlotPreset(preset, rootURL: rootURL)
                return AutoPlotPresetOverview(enabled: stored.enabled, summaryLines: stored.summaryLines)
            }
        }.value
    }

    func setEnabled(_ enabled: Bool) async -> Result<AutoPlotPresetOverview, Error> {
        let (service, rootURL) = (service, rootURL)
        return await Task.detached {
            Result {
                let stored = try service.autoPlotPresets.setAutoPlotEnabled(enabled, for: ThreeOmegaAutoPlotPreset.self, rootURL: rootURL)
                return AutoPlotPresetOverview(enabled: stored.enabled, summaryLines: stored.summaryLines)
            }
        }.value
    }
}
