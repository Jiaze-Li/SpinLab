import AppKit
import SwiftUI

/// Library settings: the personal archive folder of each batch prefix (#599). The Inbox Agent archives a measurement
/// into the folder of its batch's prefix when no `--archive-root` is given.
struct ArchiveFoldersSettingsGroup: View {
    let library: LibraryFeatureStore
    @State private var newPrefix: String = ""
    @State private var message: String?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                Text("The Inbox Agent copies a measurement into the folder set here for its batch prefix. Without a folder for the prefix, the measurement has no archive location.")
                    .font(WorkbenchUIStyle.controlHintFont)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(ArchiveRootSettings.entries(library.librarySettings), id: \.prefix) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: AppSpacing.md) {
                        Text(entry.prefix)
                            .font(AppFontScale.groupHeader)
                            .frame(minWidth: 56, alignment: .leading)
                        Text(entry.path)
                            .font(.callout.monospaced())
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Change…") { chooseFolder(for: entry.prefix) }
                            .accessibilityIdentifier("ArchiveFolders.Change.\(entry.prefix)")
                        Button("Remove") { remove(entry.prefix) }
                            .accessibilityIdentifier("ArchiveFolders.Remove.\(entry.prefix)")
                    }
                }

                HStack(spacing: AppSpacing.md) {
                    TextField("Batch prefix, e.g. PN", text: $newPrefix)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 200)
                        .accessibilityIdentifier("ArchiveFolders.NewPrefix")
                    Button("Choose Folder…") { chooseFolder(for: newPrefix) }
                        .disabled(ArchiveRootSettings.key(newPrefix).isEmpty)
                        .accessibilityIdentifier("ArchiveFolders.Add")
                    Spacer()
                }

                if let message {
                    Text(message)
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Personal Archive Folders")
                .font(AppFontScale.groupHeader)
        }
    }

    private func chooseFolder(for prefix: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Archive Folder"
        panel.message = "Select the personal archive folder for batch prefix \(ArchiveRootSettings.key(prefix))."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch ArchiveRootSettings.setting(url, for: prefix, in: library.librarySettings) {
        case let .success(updated):
            library.librarySettings = updated
            library.librarySettingsStore.save(updated)
            message = nil
            newPrefix = ""
        case let .failure(refusal):
            message = refusal.text
        }
    }

    private func remove(_ prefix: String) {
        let updated = ArchiveRootSettings.removing(prefix, from: library.librarySettings)
        library.librarySettings = updated
        library.librarySettingsStore.save(updated)
        message = nil
    }
}
