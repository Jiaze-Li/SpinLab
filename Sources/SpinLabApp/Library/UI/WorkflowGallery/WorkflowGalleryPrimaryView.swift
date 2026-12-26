import SwiftUI
import SpinLabDomain

struct WorkflowGalleryPrimaryView: View {
    @AppContext private var appState: any LibraryAppContext
    let workflowID: String
    @Bindable var galleryState: WorkflowGalleryState

    private var libraryRootURL: URL? {
        guard let rootPath = appState.library.librarySettings.rootPath, !rootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: rootPath)
    }

    private var workflowDisplayName: String {
        let defs = appState.workflowDefinitions.isEmpty ? appState.workbenchWorkflowDefinitions : appState.workflowDefinitions
        if let def = defs.first(where: { WorkflowKey.isSame($0.id, workflowID) }) {
            return def.displayName.isEmpty ? def.id : def.displayName
        }
        if WorkflowKey.threeOmega.matches(workflowID) { return "3ω" }
        return workflowID
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header control bar
            galleryHeader
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)

            Divider()

            // Main Content Area
            ZStack {
                if libraryRootURL == nil {
                    ContentUnavailableView(
                        "Library Root Not Configured",
                        systemImage: "folder.badge.questionmark",
                        description: Text("Please select a Library root folder in Library Settings to browse workflow charts.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if galleryState.isLoading {
                    ProgressView("Scanning library for \(workflowDisplayName) charts...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = galleryState.errorMessage {
                    ContentUnavailableView(
                        "Workflow Gallery Query Failed",
                        systemImage: "exclamationmark.triangle",
                        description: Text(error)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if galleryState.items.isEmpty && !(galleryState.queryResult?.unreadableSampleIndices.isEmpty ?? true) {
                    ContentUnavailableView(
                        "Index Read Failure",
                        systemImage: "exclamationmark.triangle",
                        description: Text("Could not read results_index.json for \(galleryState.queryResult?.unreadableSampleIndices.count ?? 0) samples: \(galleryState.queryResult?.unreadableSampleIndices.joined(separator: ", ") ?? "").")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if galleryState.items.isEmpty {
                    ContentUnavailableView(
                        "No Charts Found",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("No saved charts for \(workflowDisplayName) were found across any samples in the library.")
                    )
                } else if galleryState.displayItems.isEmpty {
                    ContentUnavailableView.search(text: galleryState.searchText)
                } else if let rootURL = libraryRootURL {
                    ScrollView(.vertical) {
                        VStack(spacing: 12) {
                            if let unreadable = galleryState.queryResult?.unreadableSampleIndices, !unreadable.isEmpty {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.yellow)
                                    Text("Warning: Failed to read indices for \(unreadable.count) samples: \(unreadable.joined(separator: ", "))")
                                        .font(.caption)
                                    Spacer()
                                }
                                .padding(8)
                                .background(Color.yellow.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                            }

                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 14)],
                                spacing: 14
                            ) {
                                ForEach(galleryState.displayItems) { item in
                                    WorkflowGalleryThumbnailCard(
                                        item: item,
                                        isSelected: galleryState.selectedItem?.id == item.id,
                                        libraryRootURL: rootURL,
                                        onSelect: {
                                            galleryState.selectItem(item)
                                        },
                                        onDoubleClick: {
                                            galleryState.selectItem(item)
                                            galleryState.openFullScreen()
                                        }
                                    )
                                }
                            }
                            .padding(16)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $galleryState.isFullScreenPresented) {
            if let selected = galleryState.selectedItem, let rootURL = libraryRootURL {
                WorkflowGalleryFullScreenView(
                    item: selected,
                    libraryRootURL: rootURL,
                    onDismiss: {
                        galleryState.isFullScreenPresented = false
                    }
                )
            }
        }
        .task(id: "\(workflowID)-\(libraryRootURL?.path ?? "")") {
            await loadGalleryData()
        }
    }

    private var galleryHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                // Title and Count
                HStack(spacing: 8) {
                    Text(workflowDisplayName)
                        .font(.title2)
                        .fontWeight(.semibold)

                    Text("\(galleryState.items.count)")
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color(nsColor: .secondaryLabelColor).opacity(0.15))
                        .foregroundStyle(.secondary)
                        .clipShape(Capsule())
                }

                Spacer()

                // Filter Picker
                Picker("Filter", selection: $galleryState.filterOption) {
                    ForEach(WorkflowGalleryFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 130)

                // Sort Order Picker
                Picker("Sort", selection: $galleryState.sortOrder) {
                    ForEach(WorkflowGallerySortOrder.allCases) { sort in
                        Text(sort.rawValue).tag(sort)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 130)
            }

            // Search Bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search by sample key or plot title...", text: $galleryState.searchText)
                    .textFieldStyle(.plain)

                if !galleryState.searchText.isEmpty {
                    Button {
                        galleryState.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 1)
            )
        }
    }

    private func loadGalleryData() async {
        guard let rootURL = libraryRootURL else {
            galleryState.clearForUnconfiguredRoot()
            return
        }
        let defs = appState.workflowDefinitions.isEmpty ? appState.workbenchWorkflowDefinitions : appState.workflowDefinitions
        await galleryState.loadGallery(
            workflowID: workflowID,
            libraryRootURL: rootURL,
            workflowDefinitions: defs
        )
    }
}
