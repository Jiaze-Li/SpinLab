import AppKit
import SwiftUI

/// Dedicated full-featured modal gallery sheet for browsing all saved plots of a specific sample.
///
/// Reuses P1 Workflow Gallery components:
/// - `WorkflowThumbnailCache` for bounded, downsampled image decoding
/// - `WorkflowGalleryThumbnailCard` for card display and missing file placeholders
/// - `WorkflowGalleryDetailView` for provenance, parameters, and input files
/// - `WorkflowGalleryFullScreenView` for full-resolution pan/zoom inspection
struct SamplePlotsGallerySheet: View {
    @AppContext private var appState: any LibraryAppContext
    let sampleKey: String
    var sampleUIDText: String = "Not issued yet"
    let sampleDisplayName: String
    var formalPlots: [FormalPlotSummary] = []
    var initialFormalID: String?
    var loadWarning: String?
    var onFormalPlotDeleted: (() -> Void)?
    let items: [WorkflowGalleryItem]
    let initialSelectedItem: WorkflowGalleryItem?
    let libraryRootURL: URL?
    let canDeleteChart: Bool
    let onDeleteChart: ((WorkbenchResultReference) -> Bool)?
    let onDismiss: () -> Void

    @State private var galleryState = WorkflowGalleryState()
    @State private var fullScreenItem: WorkflowGalleryItem? = nil
    @State private var pendingDeleteRef: WorkbenchResultReference? = nil
    @State private var isShowingDeleteConfirm: Bool = false
    @State private var deleteErrorMessage: String? = nil

    @State private var selectedID: String?

    var body: some View {
        let entries = galleryState.sampleEntries(formalPlots: formalPlots)
        let selection = entries.first { $0.id == selectedID } ?? entries.first
        VStack(spacing: 0) {
            // Header Bar
            headerBar
                .padding(.horizontal, AppSpacing.xl)
                .padding(.vertical, AppSpacing.md)
                .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            if let deleteErrorMessage {
                GalleryDeleteErrorBanner(message: deleteErrorMessage) {
                    self.deleteErrorMessage = nil
                }
                .padding(.horizontal, AppSpacing.xl)
                .padding(.vertical, AppSpacing.sm)
                .background(Color.red.opacity(0.08))
                Divider()
            }

            // Main Content Area
            if let loadWarning {
                Label(loadWarning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if galleryState.items.isEmpty && formalPlots.isEmpty && loadWarning == nil {
                emptyStateView
            } else {
                HSplitView {
                    // Left: Plots Grid
                    VStack(spacing: 0) {
                        filterToolbar
                            .padding(.horizontal, AppSpacing.lg)
                            .padding(.vertical, AppSpacing.md)
                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))

                        Divider()

                        ScrollView(.vertical) {
                            if entries.isEmpty {
                                ContentUnavailableView(
                                    "No Matching Plots",
                                    systemImage: "magnifyingglass",
                                    description: Text("Try adjusting your search query or filter options.")
                                )
                                .padding(.top, AppSpacing.xxl)
                            } else {
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: AppSpacing.lg)],
                                    spacing: AppSpacing.lg
                                ) {
                                    ForEach(entries) { entry in
                                        switch entry {
                                        case .formal(let plot):
                                            FormalPlotCard(plot: plot, selected: selection?.id == entry.id) {
                                                selectedID = entry.id
                                            }
                                        case .chart(let item):
                                            chartCard(item, selected: selection?.id == entry.id)
                                        }
                                    }
                                }
                                .padding(AppSpacing.lg)
                            }
                        }
                    }
                    .frame(minWidth: 420, maxWidth: .infinity)

                    // Right: Inspector / Detail Pane
                    Group {
                        if case let .formal(plot) = selection {
                            FormalPlotPreview(
                                plot: plot, canDelete: canDeleteChart,
                                onDismiss: onDismiss, onDeleted: onFormalPlotDeleted
                            )
                            .id("\(plot.id):\(plot.revision)")
                        } else if case let .chart(item) = selection {
                            WorkflowGalleryDetailView(galleryState: galleryState)
                                .onChange(of: item, initial: true) { _, chart in galleryState.selectItem(chart) }
                        }
                    }
                    .frame(minWidth: 340, idealWidth: 410, maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: 880, minHeight: 620)
        .onAppear {
            selectedID = initialFormalID.map { "plot:" + $0 } ?? initialSelectedItem?.id
            galleryState.configureForSample(
                items: items,
                libraryRootURL: libraryRootURL,
                preselectedItem: initialSelectedItem
            )
        }
        .onChange(of: items) { _, newItems in
            if newItems.isEmpty && (galleryState.filterOption == .validOnly || galleryState.filterOption == .missingOnly) {
                galleryState.filterOption = .all
            }
            deleteErrorMessage = nil
            galleryState.configureForSample(
                items: newItems,
                libraryRootURL: libraryRootURL,
                preselectedItem: galleryState.selectedItem
            )
        }
        .onChange(of: appState.library.currentSelectionSampleId) { _, newSampleId in
            if newSampleId != sampleKey {
                onDismiss()
            }
        }
        // The detail pane's "View Full Size" button only raises this flag; route it to this sheet's own presenter.
        .onChange(of: galleryState.isFullScreenPresented) { _, requested in
            guard requested else { return }
            galleryState.isFullScreenPresented = false
            if let selected = galleryState.selectedItem, selected.imageStatus == .available {
                fullScreenItem = selected
            }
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
                    let result = Self.applyDeletion(
                        ref: ref,
                        items: galleryState.items,
                        onDeleteChart: onDeleteChart
                    )
                    if result.didDelete {
                        deleteErrorMessage = nil
                        galleryState.configureForSample(
                            items: result.items,
                            libraryRootURL: libraryRootURL,
                            preselectedItem: result.items.first
                        )
                    } else {
                        deleteErrorMessage = appState.library.librarySampleEditError ?? "Failed to delete chart."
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

    private func chartCard(_ item: WorkflowGalleryItem, selected: Bool) -> some View {
        WorkflowGalleryThumbnailCard(
            item: item,
            isSelected: selected,
            libraryRootURL: libraryRootURL ?? URL(fileURLWithPath: "/"),
            onSelect: {
                selectedID = item.id
            },
            onDoubleClick: {
                fullScreenItem = item
            }
        )
        .contextMenu {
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

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: AppSpacing.lg) {
            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                HStack(spacing: AppSpacing.md) {
                    Text("Plots for \(sampleDisplayName)")
                        .font(.headline)
                        .lineLimit(1)
                    let count = galleryState.items.count + formalPlots.count
                    Text("\(count) \(count == 1 ? "plot" : "plots")")
                        .font(WorkbenchUIStyle.controlLabelFont)
                        .padding(.horizontal, AppSpacing.sm)
                        .padding(.vertical, AppSpacing.xxs)
                        .background(Color.secondary.opacity(0.15))
                        .clipShape(Capsule())
                }
                Text("Sample UID: \(sampleUIDText)")
                    .font(WorkbenchUIStyle.controlHintFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("Done") {
                onDismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Filter Toolbar

    private var filterToolbar: some View {
        HStack(spacing: AppSpacing.md) {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "magnifyingglass")
                    .font(WorkbenchUIStyle.controlHintFont)
                    .foregroundStyle(.secondary)
                TextField("Search plots...", text: $galleryState.searchText)
                    .textFieldStyle(.plain)
                    .font(WorkbenchUIStyle.controlValueFont)
                if !galleryState.searchText.isEmpty {
                    Button {
                        galleryState.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(WorkbenchUIStyle.controlHintFont)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.xs)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
            )

            Spacer()

            Picker("Filter", selection: $galleryState.filterOption) {
                ForEach(WorkflowGalleryFilter.allCases.filter { !galleryState.items.isEmpty || $0 == .all || $0 == .multiSampleOnly }) { opt in
                    Text(filterLabel(opt)).tag(opt)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)

            Picker("Sort", selection: $galleryState.sortOrder) {
                ForEach(WorkflowGallerySortOrder.allCases) { ord in
                    Text(ord.rawValue).tag(ord)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
        }
    }

    private func filterLabel(_ option: WorkflowGalleryFilter) -> String {
        switch option {
        case .all: return "All Plots"
        case .multiSampleOnly: return option.rawValue
        case .validOnly: return "Available legacy charts"
        case .missingOnly: return "Missing legacy files"
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        ContentUnavailableView(
            "No Plots Saved",
            systemImage: "photo.badge.plus",
            description: Text("There are no experimental plots indexed for this sample.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    /// Executes `onDeleteChart` and returns the remaining items only if deletion succeeded.
    /// When deletion fails (returns `false` or `nil`), all items are preserved so nothing is silently hidden.
    static func applyDeletion(
        ref: WorkbenchResultReference,
        items: [WorkflowGalleryItem],
        onDeleteChart: ((WorkbenchResultReference) -> Bool)?
    ) -> (items: [WorkflowGalleryItem], didDelete: Bool) {
        guard onDeleteChart?(ref) == true else {
            return (items, false)
        }
        let updated = items.filter { !$0.matchesDeletionTarget(ref) }
        return (updated, true)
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

/// Shared inline error banner for chart-deletion failures in Gallery views.
struct GalleryDeleteErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .accessibilityIdentifier("Gallery.DeleteErrorBanner")
    }
}
