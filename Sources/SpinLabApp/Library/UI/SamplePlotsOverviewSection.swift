import SwiftUI

/// Shows the selected Sample’s saved Plots and opens the full gallery.
struct SamplePlotsOverviewSection: View {
    let sampleKey: String
    var sampleUIDText: String = "Not issued yet"
    let sampleDisplayName: String
    let canDeleteChart: Bool
    var formalPlots: [FormalPlotSummary] = []
    var formalPlotsLoadError: String? = nil
    var onFormalPlotDeleted: (() -> Void)? = nil
    @State private var selectedFormalID: String?

    @State private var isShowingGallerySheet: Bool = false
    private let cardWidth: CGFloat = 180

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            // Section Header
            sectionHeader

            // Content Area
            if formalPlots.isEmpty {
                emptyStateView
            } else {
                if let warning = formalPlotsLoadError {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(.orange)
                }
                plotsGridView
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("SamplePlotsOverview.Section")
        .sheet(isPresented: $isShowingGallerySheet) {
            SamplePlotsGallerySheet(
                sampleKey: sampleKey,
                sampleUIDText: sampleUIDText,
                sampleDisplayName: sampleDisplayName,
                formalPlots: formalPlots,
                initialFormalID: selectedFormalID,
                loadWarning: formalPlotsLoadError,
                onFormalPlotDeleted: onFormalPlotDeleted,
                canDeleteChart: canDeleteChart,
                onDismiss: {
                    isShowingGallerySheet = false
                    selectedFormalID = nil
                }
            )
        }
    }

    // MARK: - Section Header

    private var sectionHeader: some View {
        HStack(alignment: .center, spacing: AppSpacing.md) {
            Text("Plots")
                .font(AppFontScale.sectionHeader)

            let totalCount = formalPlots.count
            if totalCount > 0 {
                Text("\(totalCount)")
                    .font(WorkbenchUIStyle.controlLabelFont)
                    .padding(.horizontal, AppSpacing.sm)
                    .padding(.vertical, AppSpacing.xxs)
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(Capsule())
                    .accessibilityIdentifier("SamplePlotsOverview.BadgeCount")
                    .accessibilityValue("\(totalCount)")
            }

            Spacer()

            if totalCount > 0 {
                Button {
                    selectedFormalID = nil
                    isShowingGallerySheet = true
                } label: {
                    HStack(spacing: AppSpacing.xs) {
                        Text("View All")
                        Image(systemName: "chevron.right")
                            .font(WorkbenchUIStyle.controlHintFont)
                    }
                    .font(WorkbenchUIStyle.controlLabelFont)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .help("Browse all \(totalCount) plots for this sample in full gallery")
                .accessibilityLabel("View All")
                .accessibilityIdentifier("SamplePlotsOverview.ViewAllButton")
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        let (icon, title, detail): (String, String, String) = {
            if let formalPlotsLoadError {
                return ("exclamationmark.triangle", "Saved plots could not be loaded", formalPlotsLoadError)
            }
            return ("photo.badge.plus", "No plots saved for this sample", "Plots saved from the Workbench will appear here.")
        }()
        return VStack(spacing: AppSpacing.sm) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(formalPlotsLoadError == nil ? Color.secondary.opacity(0.6) : Color.orange)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.xxl)
        .padding(.horizontal, AppSpacing.lg)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("SamplePlotsOverview.EmptyState")
        .accessibilityLabel(title)
    }

    // MARK: - Plots Grid

    private var plotsGridView: some View {
        ScrollView(.vertical) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth, maximum: 260), spacing: AppSpacing.lg, alignment: .top)], alignment: .leading, spacing: AppSpacing.lg) {
                ForEach(formalPlots) { plot in
                    FormalPlotCard(plot: plot, selected: false) {
                        selectedFormalID = plot.id
                        isShowingGallerySheet = true
                    }
                }
            }
            .padding(.vertical, AppSpacing.xxs)
            .accessibilityIdentifier("SamplePlotsOverview.Grid")
        }
    }
}
