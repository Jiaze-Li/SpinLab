import SwiftUI

// MARK: - Dialogs + Sheets modifier

/// Attaches the confirmation dialog and the change-log sheet to LibraryView's
/// root view. Extracting them into a ViewModifier keeps LibraryView.body shallow enough
/// for the Swift type-checker to handle without timeouts.
struct LibraryDialogsModifier: ViewModifier {
    // Confirmation dialog
    let pendingSelectionChangeDialogBinding: Binding<Bool>
    let pendingPrompt: String?
    let onSaveAndSwitch: () -> Void
    let onDiscardAndSwitch: () -> Void
    let onCancelSwitch: () -> Void

    // Sample change log sheet
    @Binding var isShowingSampleChangeLog: Bool
    let selectedSample: LibrarySample?
    let changeLog: (entries: [LibrarySampleChangeLogEntry], error: String?)

    func body(content: Content) -> some View {
        let msg = pendingPrompt ?? "You have unsaved sample edits."
        content
            .confirmationDialog("Unsaved Edits", isPresented: pendingSelectionChangeDialogBinding, titleVisibility: .visible) {
                Button("Save and Switch") { onSaveAndSwitch() }
                Button("Discard and Switch", role: .destructive) { onDiscardAndSwitch() }
                Button("Cancel", role: .cancel) { onCancelSwitch() }
            } message: {
                Text(msg)
            }
            .sheet(isPresented: $isShowingSampleChangeLog) {
                SampleChangeLogSheetView(
                    sample: selectedSample,
                    entries: changeLog.entries,
                    error: changeLog.error,
                    isPresented: $isShowingSampleChangeLog
                )
            }
    }
}

// MARK: - Shared helpers

private let logDateTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
}()

private func displayValue(_ value: String?) -> String {
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
    return (trimmed?.isEmpty == false) ? trimmed! : "∅"
}

// MARK: - Sample Change Log Sheet

struct SampleChangeLogSheetView: View {
    let sample: LibrarySample?
    let entries: [LibrarySampleChangeLogEntry]
    let error: String?
    @Binding var isPresented: Bool

    var body: some View {
        NavigationStack {
            if let sample {
                List {
                    if let error {
                        Text("The history of this sample cannot be read: \(error)")
                            .foregroundStyle(.red)
                    } else if entries.isEmpty {
                        Text("No change log records for this sample.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(entries) { entry in
                            Section {
                                ForEach(entry.changes, id: \.self) { change in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(change.key)
                                            .font(.caption.weight(.semibold))
                                        Text("\(displayValue(change.oldValue)) -> \(displayValue(change.newValue))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } header: {
                                Text("\(logDateTimeFormatter.string(from: entry.changedAt)) · \(entry.source)")
                            }
                        }
                    }
                }
                .navigationTitle("\(sample.batchId) · \(sample.substrateDisplay)")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { isPresented = false }
                    }
                }
            } else {
                ContentUnavailableView(
                    "No Sample Selected",
                    systemImage: "tray",
                    description: Text("Select a sample to view change log.")
                )
            }
        }
        .frame(minWidth: 540, minHeight: 420)
    }
}
