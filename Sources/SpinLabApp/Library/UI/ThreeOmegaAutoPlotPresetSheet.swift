import SwiftUI
import SpinLabDomain

/// The Library-level 3ω automatic plot preset (#452), next to the AFM one and built the same way. The values
/// come from the 3ω Workbench ("Use current Workbench settings") and take effect only after Apply.
struct ThreeOmegaAutoPlotPresetSheet: View {
    @AppContext private var appState: any LibraryAppContext
    @Binding var isPresented: Bool

    @State private var applied: AutoPlotPresetOverview?
    @State private var draft: AutoPlotPresetDraft?
    @State private var loadProblem: String?
    @State private var isLoading = true
    @State private var isBusy = false
    @State private var message: String?
    @State private var messageIsError = false

    private var unavailable: String? { appState.autoPlotUnavailableReason }

    var body: some View {
        AdaptiveSheet(minWidth: 560) {
            HStack {
                Text("3ω Automatic Plot")
                    .font(AppFontScale.groupHeader)
                Spacer()
                Button { isPresented = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                statusBlock
                if let unavailable {
                    Text(unavailable).font(.callout).foregroundStyle(.orange)
                }
                presetBlock
                recentBlock
            }
            .disabled(isLoading)
        } actions: {
            HStack(spacing: AppSpacing.sm) {
                if let message {
                    Text(message).font(.callout).foregroundStyle(messageIsError ? Color.red : Color.secondary)
                }
                Spacer()
                Button("Use Current Workbench Settings") { fillFromWorkbench() }
                    .buttonStyle(.bordered)
                    .disabled(unavailable != nil || isBusy)
                    .accessibilityIdentifier("autoPlot3w.fillFromWorkbench")
                Button("Apply") { apply() }
                    .buttonStyle(.borderedProminent)
                    .disabled(unavailable != nil || isBusy || draft == nil)
                    .accessibilityIdentifier("autoPlot3w.apply")
            }
        }
        .task { await load() }
    }

    // MARK: Sections

    private var statusBlock: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                Toggle("Plot automatically when new 3ω measurements are filed", isOn: Binding(
                    get: { applied?.enabled ?? false },
                    set: { setEnabled($0) }
                ))
                .disabled(applied == nil || unavailable != nil || isBusy)
                .accessibilityIdentifier("autoPlot3w.enabled")
                Text(statusText).font(.callout).foregroundStyle(.secondary)
                Text("Each Sample of a filed batch gets one plot per device and, where two or more devices with a readable angle were measured at the same temperature, one comparison across crystal directions. Only plots are saved; results such as α and β still need your confirmation. A plot you delete is not drawn again for the same data.")
                    .font(.callout).foregroundStyle(.secondary)
                if let loadProblem {
                    Text(loadProblem).font(.callout).foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var statusText: String {
        guard let applied else { return "No preset applied yet. Use the current Workbench settings, press Apply, then switch automatic plotting on." }
        return (applied.enabled ? "On." : "Off.") + (draft != nil ? " The values below are not applied yet." : "")
    }

    private var presetBlock: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                Text(draft != nil ? "Values to apply" : "Applied preset").font(AppFontScale.groupHeader)
                let lines = draft?.summaryLines ?? applied?.summaryLines ?? []
                if lines.isEmpty {
                    Text("Open 3ω measurements in the Workbench, choose the plot and its settings there, then use them here.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(lines, id: \.self) { line in
                    Text(line).font(.callout)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var recentBlock: some View {
        let reports = appState.autoPlotReports.filter { $0.workflowID == WorkflowKey.threeOmega.rawValue }.suffix(5).reversed()
        if !reports.isEmpty {
            GroupBox {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Recent automatic plots").font(AppFontScale.groupHeader)
                    ForEach(Array(reports)) { report in
                        Text(report.displayText)
                            .font(.callout)
                            .foregroundStyle(report.result.isSuccess ? Color.secondary : Color.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Actions

    private func load() async {
        isLoading = true
        switch await appState.threeOmegaAutoPlotPresets?.load() ?? .success(nil) {
        case let .success(overview): applied = overview
        case let .failure(error): loadProblem = error.localizedDescription
        }
        isLoading = false
    }

    private func fillFromWorkbench() {
        guard let next = appState.threeOmegaAutoPlotPresets?.draftFromWorkbench() else {
            show("The 3ω Workbench settings could not be read.", error: true)
            return
        }
        draft = next
        show("Taken from the 3ω Workbench. Press Apply to use it.", error: false)
    }

    private func apply() {
        guard let draft else { return }
        guard let editor = appState.threeOmegaAutoPlotPresets else { return show("No standard Library is open.", error: true) }
        isBusy = true
        Task {
            let result = await editor.apply(draft, enabled: applied?.enabled ?? false)
            isBusy = false
            switch result {
            case let .success(stored):
                applied = stored
                self.draft = nil
                loadProblem = nil
                show(stored.enabled ? "Applied. New 3ω imports will be plotted." : "Applied. Switch automatic plotting on to use it.", error: false)
            case let .failure(error):
                show(error.localizedDescription, error: true)
            }
        }
    }

    private func setEnabled(_ enabled: Bool) {
        guard let editor = appState.threeOmegaAutoPlotPresets else { return show("No standard Library is open.", error: true) }
        isBusy = true
        Task {
            let result = await editor.setEnabled(enabled)
            isBusy = false
            switch result {
            case let .success(stored):
                applied = stored
                show(enabled ? "Automatic plotting is on." : "Automatic plotting is off.", error: false)
            case let .failure(error):
                show(error.localizedDescription, error: true)
            }
        }
    }

    private func show(_ text: String, error: Bool) {
        message = text
        messageIsError = error
    }
}
