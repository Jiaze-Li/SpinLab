import AppKit
import Combine
import SwiftUI

/// Plots-first grid shown in the Sample Workspace's Primary pane (PR 3). It was
/// previously a horizontal strip in `LibraryDetailView`.
/// Displays every experimental plot associated with the selected sample.
///
/// Features:
/// - Sample results loaded by `SamplePlotsOverviewState`
/// - Surfacing 7 historical unlinked charts and any multi-sample comparison charts
/// - Instant first-plot preview without vertical scrolling on standard window heights
/// - Missing PNG detection with explicit placeholder cards and preserved metadata
/// - Clickable thumbnails opening full provenance sheet (`SamplePlotsGallerySheet`)
/// - Double-click opening full-resolution pan/zoom canvas (`WorkflowGalleryFullScreenView`)
/// - "View All" gallery entrance ensuring full-width exploration even in narrow columns
/// - Bounded, lazy thumbnail caching via `WorkflowThumbnailCache`
struct SamplePlotsOverviewSection: View {
    let sampleKey: String
    var sampleUIDText: String = "Not issued yet"
    let sampleDisplayName: String
    let libraryRootURL: URL?
    let workbenchResults: WorkbenchResultsIndex?
    let measurementPlotIndex: MeasurementPlotIndex?
    let workflowDefinitions: [WorkflowDefinition]
    let canDeleteChart: Bool
    let onDeleteChart: ((WorkbenchResultReference) -> Bool)?
    var deleteErrorMessage: String? = nil
    var onDismissDeleteError: (() -> Void)? = nil
    var onItemsLoaded: (([WorkflowGalleryItem]) -> Void)? = nil
    var formalPlots: [FormalPlotSummary] = []
    var formalPlotsLoadError: String? = nil
    var onFormalPlotDeleted: (() -> Void)? = nil
    @State private var selectedFormalID: String?

    @State private var overview = SamplePlotsOverviewState()
    @State private var isShowingGallerySheet: Bool = false
    @State private var selectedItemForSheet: WorkflowGalleryItem? = nil
    @State private var fullScreenItem: WorkflowGalleryItem? = nil
    @State private var pendingDeleteRef: WorkbenchResultReference? = nil
    @State private var isShowingDeleteConfirm: Bool = false
    @State private var fallbackDeleteError: String? = nil
    private let diskPollTimer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()
    private let cardWidth: CGFloat = 180

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            // Section Header
            sectionHeader

            if let activeDeleteError = deleteErrorMessage ?? fallbackDeleteError {
                GalleryDeleteErrorBanner(message: activeDeleteError) {
                    fallbackDeleteError = nil
                    onDismissDeleteError?()
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: AppSpacing.sm))
            }

            // Content Area
            if overview.items.isEmpty && formalPlots.isEmpty {
                emptyStateView
            } else {
                if let warning = partialLoadWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(.orange)
                }
                plotsGridView
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("SamplePlotsOverview.Section")
        .onAppear {
            refreshItems()
            checkDiskUpdates()
        }
        .onReceive(diskPollTimer) { _ in
            checkDiskUpdates()
        }
        .onChange(of: sampleKey) { _, _ in
            overview.lastKnownDiskModDate = nil
            fallbackDeleteError = nil
            refreshItems()
            checkDiskUpdates()
        }
        .onChange(of: workbenchResults) { _, _ in
            refreshItems(invalidateCache: true)
        }
        .onChange(of: measurementPlotIndex) { _, _ in
            refreshItems()
        }
        .onChange(of: libraryRootURL) { _, _ in
            refreshItems()
        }
        .sheet(isPresented: $isShowingGallerySheet) {
            SamplePlotsGallerySheet(
                sampleKey: sampleKey,
                sampleUIDText: sampleUIDText,
                sampleDisplayName: sampleDisplayName,
                formalPlots: formalPlots,
                initialFormalID: selectedFormalID,
                loadWarning: partialLoadWarning,
                onFormalPlotDeleted: onFormalPlotDeleted,
                items: overview.items,
                initialSelectedItem: selectedItemForSheet,
                libraryRootURL: libraryRootURL,
                canDeleteChart: canDeleteChart,
                onDeleteChart: onDeleteChart,
                onDismiss: {
                    isShowingGallerySheet = false
                    selectedFormalID = nil
                    selectedItemForSheet = nil
                }
            )
        }
        .sheet(item: $fullScreenItem) { item in
            if let root = libraryRootURL {
                WorkflowGalleryFullScreenView(
                    item: item,
                    libraryRootURL: root,
                    onDismiss: { fullScreenItem = nil }
                )
            }
        }
        .confirmationDialog(
            "Delete Chart?",
            isPresented: $isShowingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Chart", role: .destructive) {
                if let ref = pendingDeleteRef {
                    if onDeleteChart?(ref) == true {
                        fallbackDeleteError = nil
                        refreshItems(invalidateCache: true)
                    } else if deleteErrorMessage == nil {
                        fallbackDeleteError = "Failed to delete chart."
                    }
                }
                pendingDeleteRef = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteRef = nil
            }
        } message: {
            Text("This will remove the chart from active views and archive its image and manifest for recovery.")
        }
    }

    // MARK: - Section Header

    private var sectionHeader: some View {
        HStack(alignment: .center, spacing: AppSpacing.md) {
            Text("Plots")
                .font(AppFontScale.sectionHeader)

            let totalCount = overview.items.count + formalPlots.count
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
                    selectedItemForSheet = nil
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
            switch overview.loadIssue {
            case .noLibraryRoot:
                return ("externaldrive.badge.xmark", "No Library root selected", "Choose a Library root in Library Management to load plots.")
            case .libraryRootMissing:
                return ("externaldrive.badge.exclamationmark", "Library root not found", "The Library folder is missing or unreachable, so plots cannot be loaded.")
            case .indexUnreadable:
                return ("exclamationmark.triangle", "Plot index could not be read", "This sample's results index exists but is unreadable. No plots are shown.")
            case nil:
                return ("photo.badge.plus", "No plots saved for this sample", "Plots saved from the Workbench will appear here.")
            }
        }()
        return VStack(spacing: AppSpacing.sm) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(overview.loadIssue == nil && formalPlotsLoadError == nil ? Color.secondary.opacity(0.6) : Color.orange)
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
                        selectedItemForSheet = nil
                        selectedFormalID = plot.id
                        isShowingGallerySheet = true
                    }
                }
                ForEach(overview.items) { item in
                    WorkflowGalleryThumbnailCard(
                        item: item,
                        isSelected: false,
                        libraryRootURL: libraryRootURL ?? URL(fileURLWithPath: "/"),
                        onSelect: {
                            selectedFormalID = nil
                            selectedItemForSheet = item
                            isShowingGallerySheet = true
                        },
                        onDoubleClick: {
                            fullScreenItem = item
                        }
                    )
                    .contextMenu {
                        Button("View Details & Provenance") {
                            selectedFormalID = nil
                            selectedItemForSheet = item
                            isShowingGallerySheet = true
                        }
                        Button("Full Screen") {
                            fullScreenItem = item
                        }
                        if canDeleteChart, let ref = makeResultReference(from: item) {
                            Divider()
                            Button("Delete Chart...", role: .destructive) {
                                pendingDeleteRef = ref
                                isShowingDeleteConfirm = true
                            }
                        }
                    }
                }
            }
            .padding(.vertical, AppSpacing.xxs)
            .accessibilityIdentifier("SamplePlotsOverview.Grid")
        }
    }

    private var partialLoadWarning: String? {
        if let formalPlotsLoadError { return "Saved plots could not be loaded: " + formalPlotsLoadError }
        switch overview.loadIssue {
        case .indexUnreadable: return "The sample’s chart index could not be read."
        case .libraryRootMissing, .noLibraryRoot: return "The Library folder is unavailable."
        case nil: return nil
        }
    }

    // MARK: - Helpers

    private func checkDiskUpdates() {
        if overview.indexChanged(sampleKey: sampleKey, rootURL: libraryRootURL) {
            refreshItems(invalidateCache: true)
        }
    }

    private func refreshItems(invalidateCache: Bool = false) {
        overview.refresh(
            sampleKey: sampleKey, rootURL: libraryRootURL, workflowDefinitions: workflowDefinitions,
            results: workbenchResults, plotIndex: measurementPlotIndex, invalidateCache: invalidateCache
        )
        onItemsLoaded?(overview.items)
    }

    private func makeResultReference(from item: WorkflowGalleryItem) -> WorkbenchResultReference? {
        WorkbenchResultReference(
            chartIdentityKey: item.chartIdentityKey,
            chartImagePath: item.chartImagePath,
            manifestPath: item.manifestPath,
            workflowID: item.rawWorkflowID,
            generatedAt: item.generatedAt,
            tabKey: item.tabKey
        )
    }
}
