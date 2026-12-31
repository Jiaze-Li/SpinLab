import SwiftUI

struct LibrarySettingsSectionView: View {
    @Binding var isExpanded: Bool

    let library: LibraryFeatureStore

    let onChooseLibraryRoot: () -> Void
    let onVerifyRoot: () -> Void
    let onSyncFiles: () -> Void
    let onBackfillSidecars: () -> Void
    @State private var uidBackfillPendingCount: Int?
    let onChooseBackupPath: () -> Void
    let onSyncBackup: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            CollapsibleSectionHeader(title: "Library Settings", isExpanded: $isExpanded)

            if isExpanded {
                GroupBox {
                    VStack(alignment: .leading, spacing: AppSpacing.md) {
                        MetadataValueRow(
                            label: "Library Root",
                            value: library.librarySettings.rootPath ?? "Not set",
                            monospaced: true
                        )
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)

                        HStack {
                            Button("Choose Library Root") {
                                onChooseLibraryRoot()
                            }
                            Button("Verify Root") {
                                onVerifyRoot()
                            }
                            Button("Sync Files") {
                                onSyncFiles()
                            }
                            .disabled(library.librarySettings.rootPath == nil)
                            Button("Recompute from Rules") {
                                onBackfillSidecars()
                            }
                            .disabled(library.librarySettings.rootPath == nil)
                            Button("Issue Sample IDs…") {
                                uidBackfillPendingCount = library.previewSampleUIDBackfill()
                            }
                            .disabled(library.librarySettings.rootPath == nil)
                        }

                        if let message = library.libraryRootVerificationMessage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let path = library.libraryRootVerificationPath {
                            MetadataValueRow(label: "Verified Path", value: path, monospaced: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Library Root")
                        .font(AppFontScale.groupHeader)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        MetadataValueRow(
                            label: "Backup Path",
                            value: library.librarySettings.backupPath ?? "Not set",
                            monospaced: true
                        )
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)

                        Text("Backs up what only the Library has: samples, growth conditions, results, research topics, which file belongs where, photos and saved plots. Measurement files stay in your archive folders and are not copied again. SpinLab does this by itself once a day while it is open.")
                            .font(AppFontScale.minimumReadable)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack {
                            Button("Choose Backup Path") {
                                onChooseBackupPath()
                            }
                            Button("Sync Backup") {
                                onSyncBackup()
                            }
                            .disabled(library.librarySettings.rootPath == nil || library.librarySettings.backupPath == nil || library.libraryBackup.isRunning)
                        }

                        if let error = library.libraryBackup.error {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        } else if let message = library.libraryBackup.message {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Backup")
                        .font(AppFontScale.groupHeader)
                }

                ArchiveFoldersSettingsGroup(library: library)
            }
        }
        .confirmationDialog(
            "Issue permanent IDs to \(uidBackfillPendingCount ?? 0) existing samples?",
            isPresented: Binding(get: { (uidBackfillPendingCount ?? 0) > 0 }, set: { if !$0 { uidBackfillPendingCount = nil } }),
            titleVisibility: .visible
        ) {
            Button("Back up and issue IDs") {
                uidBackfillPendingCount = nil
                library.runSampleUIDBackfill()
            }
            Button("Cancel", role: .cancel) { uidBackfillPendingCount = nil }
        } message: {
            Text("A backup is saved first. Sample folders, measurements and plots are not moved.")
        }
    }
}

struct SearchWorkspaceSectionView: View {
    @Binding var isExpanded: Bool
    @Binding var batchIdText: String
    @Binding var substrateText: String
    @Binding var keywordText: String
    @Binding var oxygenText: String
    @Binding var temperatureText: String
    @Binding var energyText: String
    @Binding var oxygenToleranceText: String
    @Binding var temperatureToleranceText: String
    @Binding var energyToleranceText: String

    let searchHasExecuted: Bool
    let searchMatchedResults: [SearchResultItem]
    let onSearch: () -> Void
    let onClear: () -> Void
    let onSelectResult: (SearchResultItem) -> Void
    let isSelectedResult: (SearchResultItem) -> Bool
    /// Fixed result-list height; nil lets the list fill the space it is given
    /// (standalone Search page).
    var resultListHeight: CGFloat? = 180
    var showsHeader = true

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            if showsHeader {
                CollapsibleSectionHeader(title: "Search", isExpanded: $isExpanded)
            }

            if isExpanded {
                GroupBox {
                    searchOperationBox
                } label: {
                    Text("Search Conditions")
                        .font(AppFontScale.groupHeader)
                }

                GroupBox {
                    searchResultBox
                } label: {
                    Text("Search Result")
                        .font(AppFontScale.groupHeader)
                }
                .frame(maxHeight: resultListHeight == nil ? .infinity : nil)
            }
        }
    }

    private var searchOperationBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Text Conditions")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    searchInputRow(label: "Batch ID", placeholder: "contains", text: $batchIdText)
                    searchInputRow(label: "Substrate Tags", placeholder: "contains", text: $substrateText)
                    searchInputRow(label: "Global Text", placeholder: "contains", text: $keywordText)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Numeric Conditions")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    numericInputRow(label: "Oxygen Pressure", text: $oxygenText, toleranceText: $oxygenToleranceText)
                    numericInputRow(label: "Growth Temperature", text: $temperatureText, toleranceText: $temperatureToleranceText)
                    numericInputRow(label: "Energy", text: $energyText, toleranceText: $energyToleranceText)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }

            HStack(spacing: 8) {
                Button("Search") {
                    onSearch()
                }
                .buttonStyle(.borderedProminent)

                Button("Clear") {
                    onClear()
                }
                .buttonStyle(.bordered)

                Spacer()
            }

            Text("Rule: non-empty fields are AND conditions; empty fields are ignored.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var searchResultBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !searchHasExecuted {
                Text("Set conditions and click Search.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("Matched samples")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(searchMatchedResults.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if searchMatchedResults.isEmpty {
                    Text("No matched sample")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(searchMatchedResults) { result in
                                Button {
                                    onSelectResult(result)
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(result.sample.displayName)
                                            .font(.subheadline)
                                        Spacer()
                                        if let layer = result.matchedLayer {
                                            Text("Layer \(layer)")
                                                .font(WorkbenchUIStyle.controlHintFont)
                                                .foregroundStyle(.secondary)
                                        }
                                        Text("\(result.prefix)/\(result.sample.batchId)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(6)
                                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(isSelectedResult(result) ? Color.accentColor.opacity(0.15) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(height: resultListHeight)
                    .frame(minHeight: resultListHeight == nil ? 120 : nil)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: resultListHeight == nil ? .infinity : nil, alignment: .topLeading)
    }

    private func searchInputRow(label: String, placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .leading)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func numericInputRow(label: String, text: Binding<String>, toleranceText: Binding<String>) -> some View {
        // English Tag labels are long: the label sits above the fields so it never wraps mid-word.
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: AppSpacing.sm) {
                TextField("value", text: text)
                    .textFieldStyle(.roundedBorder)
                Text("±")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("tol", text: toleranceText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 52)
            }
        }
    }
}
