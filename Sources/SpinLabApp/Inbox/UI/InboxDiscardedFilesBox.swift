import SwiftUI

/// Files of dropped folders that SpinLab does not keep (#655): empty measurements and stray logs. They are shown with
/// the reason, never asked about, archived or stored; the user confirms moving them to the Trash.
struct InboxDiscardedFilesBox: View {
    @AppContext private var appState: any InboxAppContext
    @State private var isConfirming = false

    var body: some View {
        let groups = appState.inbox.pendingDiscards
        let count = groups.reduce(0) { $0 + $1.files.count }
        if count > 0 || appState.inbox.lastDiscardSummary != nil {
            GroupBox("Discarded (not kept)") {
                VStack(alignment: .leading, spacing: AppSpacing.md) {
                    if count > 0 {
                        Text("These files hold no data. They are not archived or stored, and nothing is asked about them.")
                            .font(AppFontScale.minimumReadable)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView(.vertical) {
                            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                                ForEach(groups) { group in
                                    ForEach(group.files, id: \.path) { file in
                                        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.md) {
                                            Text("\(group.root.lastPathComponent)/\(file.path)")
                                                .font(AppFontScale.minimumReadable.monospaced())
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer(minLength: AppSpacing.md)
                                            Text(InboxPageDiscardPlanner.reasonText(file.discard))
                                                .font(AppFontScale.minimumReadable)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                        Button("Move \(count) File(s) to Trash", role: .destructive) { isConfirming = true }
                            .accessibilityIdentifier("Inbox.Discarded.Trash")
                    }
                    if let summary = appState.inbox.lastDiscardSummary {
                        Text(summary)
                            .font(AppFontScale.minimumReadable)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .confirmationDialog("Move discarded files to the Trash?", isPresented: $isConfirming, titleVisibility: .visible) {
                Button("Move to Trash", role: .destructive) { appState.inbox.trashPendingDiscards() }
                    .accessibilityIdentifier("Inbox.Discarded.ConfirmTrash")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only files that still have the planned bytes are moved. The personal archive and the Library are never changed.")
            }
        }
    }
}
