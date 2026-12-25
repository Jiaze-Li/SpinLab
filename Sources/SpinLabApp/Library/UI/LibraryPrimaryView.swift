import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SpinLabCore

/// Library's Primary-pane content. Owns Primary-only leaf state (search
/// fields, section-collapse flags read only here, transient task handles)
/// directly as `@State`, and shares cross-pane state through `state`
/// (`LibraryWorkspaceState`, owned by `RootSplitView`).
@MainActor
struct LibraryPrimaryView: View {
    @AppContext var appState: any LibraryAppContext
    @Environment(\.openWindow) private var openWindow
    @Bindable var state: LibraryWorkspaceState

    @State var isShowingCreateSampleSheet = false

    var body: some View {
        librarySettingsColumn
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Lifecycle, selection sync, projection loading, persistence and global
        // dialogs live in LibraryWorkspaceHost, not here.
        .sheet(isPresented: $isShowingCreateSampleSheet) {
            CreateNativeSampleSheetView(
                isPresented: $isShowingCreateSampleSheet,
                initialBatchId: selectedBatchId
            )
        }
    }

    var librarySettingsColumn: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                libraryColumnHeader

                LibraryActionMessage()

                librarySettingsSection
            }
            .frame(minWidth: 300, maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
        }
        .animation(nil, value: selectedBatchId)
        .animation(nil, value: selectedSampleId)
    }

    var lib: LibraryFeatureStore {
        appState.library
    }

    func openRecomputeWindow() {
        appState.library.openRecomputePreview()
        openWindow(id: "recompute-preview")
    }

    // Drawer selection (Existing Drawer / search list).
    var selectedBatchId: String? {
        get { appState.library.librarySelectedBatchId }
        nonmutating set { appState.library.librarySelectedBatchId = newValue }
    }

    var selectedSampleId: String? {
        get { appState.library.librarySelectedSampleId }
        nonmutating set { appState.library.librarySelectedSampleId = newValue }
    }

    var libraryColumnHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Library")
                .font(AppFontScale.sectionTitle)
            Button {
                isShowingCreateSampleSheet = true
            } label: {
                Label("New Sample", systemImage: "plus")
            }
            .font(.callout)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("Library.NewSampleButton")
            Button("Export Audit") {
                presentAuditTrailExportPanel()
            }
            .font(.callout)
            .buttonStyle(.bordered)
            Button("Chart Audit") {
                appState.library.isShowingChartAudit = true
                appState.library.runChartAssetAudit()
            }
            .font(.callout)
            .buttonStyle(.bordered)
            Spacer()
            Text(AppVersion.current)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    var librarySettingsSection: some View {
        LibrarySettingsSectionView(
            isExpanded: $state.isLibrarySettingsExpanded,
            library: lib,
            onChooseLibraryRoot: {
                presentLibraryRootPanel()
            },
            onVerifyRoot: {
                appState.library.verifyLibraryRoot()
            },
            onSyncFiles: {
                appState.library.syncLibraryFromFiles(offerRecovery: true)
            },
            onBackfillSidecars: {
                openRecomputeWindow()
            },
            onChooseBackupPath: {
                presentBackupPathPanel()
            },
            onSyncBackup: {
                state.viewModel.syncLibraryBackup()
            }
        )
    }

}

// MARK: - File panels

extension LibraryPrimaryView {
    func presentLibraryRootPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Library Root"
        panel.message = "Select a folder for the SpinLab library store."
        if panel.runModal() == .OK, let url = panel.url {
            state.viewModel.updateLibraryRoot(to: url)
        }
    }

    func presentBackupPathPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Backup Path"
        panel.message = "Select a folder for Library backup sync."
        if panel.runModal() == .OK, let url = panel.url {
            appState.library.updateLibraryBackupPath(to: url)
        }
    }

    func presentAuditTrailExportPanel() {
        let panel = NSSavePanel()
        panel.title = "Export Audit Trail"
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "spinlab_audit_trail.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() != .OK {
            return
        }
        guard let destinationURL = panel.url else {
            return
        }

        do {
            let summary = try appState.exportAuditTrail(to: destinationURL)
            appState.presentAlert(
                title: "Audit Trail Exported",
                message: "Saved \(summary.entryCount) log entries to \(destinationURL.path)."
            )
        } catch {
            appState.presentAlert(
                title: "Export Failed",
                message: error.localizedDescription
            )
        }
    }
}
