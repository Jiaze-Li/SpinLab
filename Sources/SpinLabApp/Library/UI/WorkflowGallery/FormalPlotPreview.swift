import SwiftUI

struct FormalPlotCard: View {
    let plot: FormalPlotSummary
    let selected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                FormalPlotThumbnail(plotID: plot.id, size: 164)
                    .id(plot.revision)
                    .frame(maxWidth: .infinity)
                Text(plot.title).font(WorkbenchUIStyle.controlLabelFont).lineLimit(2)
                Text(FormalPlotText.detail(plot)).font(WorkbenchUIStyle.controlValueFont).lineLimit(2)
                Text(FormalPlotText.savedAt(plot)).font(WorkbenchUIStyle.controlHintFont)
                if plot.inputSet == nil {
                    Text("Damaged record").foregroundStyle(.red)
                } else if plot.isStale {
                    Text("Out of date").foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppSpacing.sm)
            .background(selected ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: AppSpacing.sm))
        }
        .buttonStyle(.plain)
        .help("Preview saved plot: " + plot.title)
        .accessibilityIdentifier("SamplePlotsOverview.FormalPlot.\(plot.id)")
    }
}

struct FormalPlotPreview: View {
    @AppContext private var appState: any LibraryAppContext
    let plot: FormalPlotSummary
    let canDelete: Bool
    let onDismiss: () -> Void
    let onDeleted: (() -> Void)?
    @State private var actionError: String?
    @State private var confirmationContext: DeletionConfirmationContext?

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            FormalPlotThumbnail(plotID: plot.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    Text(plot.title).font(AppFontScale.groupHeader)
                    Text(FormalPlotText.savedAt(plot))
                    if plot.inputSet == nil {
                        Text("This plot’s record is damaged and cannot be opened or replaced.").foregroundStyle(.red)
                    }
                    if plot.isStale {
                        Text("Out of date. Continuing uses the current data. The saved figure stays unchanged until you replace it.")
                            .foregroundStyle(.orange)
                    }
                    if let actionError { Text(actionError).foregroundStyle(.red) }
                    Text(FormalPlotText.detail(plot)).textSelection(.enabled)
                }
                .font(WorkbenchUIStyle.controlValueFont)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
            if plot.inputSet != nil {
                Button("Continue in Workbench") {
                    actionError = appState.openFormalPlotInWorkbench(plotID: plot.id)
                    if actionError == nil { onDismiss() }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("libraryPlot.open")
            }
            HStack(spacing: AppSpacing.md) {
                if plot.inputSet != nil {
                    Button("Export PDF") {
                        actionError = appState.exportFormalPlotPDF(plotID: plot.id, suggestedName: plot.title)
                    }
                }
                if canDelete && appState.library.canMutateLibraryDetailSelection {
                    Button("Delete Plot", role: .destructive) { beginDeletePlot(plot) }
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("libraryPlot.delete")
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(AppSpacing.lg)
        .sheet(item: $confirmationContext) { context in
            LibraryDeletionConfirmationSheet(context: context)
        }
    }

    private func beginDeletePlot(_ plot: FormalPlotSummary) {
        actionError = nil
        switch appState.planFormalPlotDeletion(plotID: plot.plotID) {
        case let .success(plan):
            confirmationContext = DeletionConfirmationContext(
                kind: .plot(title: plot.title, plan: plan),
                onConfirm: {
                    switch appState.commitFormalPlotDeletion(plotID: plot.plotID, plan: plan) {
                    case .success:
                        onDeleted?()
                        onDismiss()
                    case let .failure(error): actionError = error.localizedDescription
                    }
                },
                onCancel: {}
            )
        case let .failure(error):
            actionError = error.localizedDescription
        }
    }
}
