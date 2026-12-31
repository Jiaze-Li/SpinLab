import SwiftUI
import SpinLabCore

/// Lightweight overview: reuses existing trusted status only (no new scans).
struct LibraryOverviewView: View {
    @AppContext private var appState: any LibraryAppContext

    private var lib: LibraryFeatureStore { appState.library }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Library Overview")
                        .font(AppFontScale.sectionTitle)
                    Spacer()
                    Text(AppVersion.current)
                        .font(AppFontScale.minimumReadable.monospaced())
                        .foregroundStyle(.secondary)
                }

                overviewGroup("Library Root") {
                    MetadataValueRow(label: "Path", value: lib.librarySettings.rootPath ?? "Not set", monospaced: true)
                    statusLine(lib.libraryRootVerificationMessage)
                }

                overviewGroup("Backup") {
                    MetadataValueRow(label: "Path", value: lib.librarySettings.backupPath ?? "Not set", monospaced: true)
                    statusLine(lib.libraryBackup.error, isError: true)
                    statusLine(lib.libraryBackup.error == nil ? lib.libraryBackup.message : nil)
                }

                overviewGroup("Result Definitions") {
                    ResultDefinitionManagerView()
                }

                overviewGroup("Audit") {
                    statusLine(lib.chartAuditMessage ?? "No chart audit has run.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, AppSpacing.xxl)
            .padding(.vertical, AppSpacing.md)
        }
    }

    private func overviewGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(title).font(AppFontScale.groupHeader)
        }
    }

    @ViewBuilder
    private func statusLine(_ text: String?, isError: Bool = false) -> some View {
        if let text, !text.isEmpty {
            Text(text)
                .font(.callout)
                .foregroundStyle(isError ? Color.red : Color.secondary)
                .textSelection(.enabled)
        }
    }
}
