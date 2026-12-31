import AppKit
import SwiftUI

/// Dedicated full-featured modal gallery sheet for browsing all saved plots of a specific sample.
struct SamplePlotsGallerySheet: View {
    @AppContext private var appState: any LibraryAppContext
    let sampleKey: String
    var sampleUIDText: String = "Not issued yet"
    let sampleDisplayName: String
    var formalPlots: [FormalPlotSummary] = []
    var initialFormalID: String?
    var loadWarning: String?
    var onFormalPlotDeleted: (() -> Void)?
    let canDeleteChart: Bool
    let onDismiss: () -> Void

    @State private var galleryState = SampleGalleryState()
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

            // Main Content Area
            if let loadWarning {
                Label(loadWarning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if formalPlots.isEmpty && loadWarning == nil {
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
                                ForEach(entries) { plot in
                                        FormalPlotCard(plot: plot, selected: selection?.id == plot.id) {
                                            selectedID = plot.id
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
                        if let plot = selection {
                            FormalPlotPreview(
                                plot: plot, canDelete: canDeleteChart,
                                onDismiss: onDismiss, onDeleted: onFormalPlotDeleted
                            )
                            .id("\(plot.id):\(plot.revision)")
                        }
                    }
                    .frame(minWidth: 340, idealWidth: 410, maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: 880, minHeight: 620)
        .onAppear {
            selectedID = initialFormalID
        }
        .onChange(of: appState.library.librarySelectedSampleId) { _, newSampleId in
            if newSampleId != sampleKey {
                onDismiss()
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: AppSpacing.lg) {
            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                HStack(spacing: AppSpacing.md) {
                    Text("Plots for \(sampleDisplayName)")
                        .font(.headline)
                        .lineLimit(1)
                    let count = formalPlots.count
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
                ForEach(SampleGalleryState.Filter.allCases) { opt in
                    Text(opt.rawValue).tag(opt)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)

            Picker("Sort", selection: $galleryState.sortOrder) {
                ForEach(SampleGalleryState.SortOrder.allCases) { ord in
                    Text(ord.rawValue).tag(ord)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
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
}
