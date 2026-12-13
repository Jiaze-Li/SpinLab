import SwiftUI

/// Phone Growth submissions that need the user: confirm (apply once, with the confirmation) or discard.
/// Nothing here is applied automatically, and arrival order never stands in for the real growth order.
struct PhoneHeldSubmissionsButton: View {
    @AppContext private var appState: any LibraryAppContext
    @State private var isShowing = false

    var body: some View {
        if !appState.heldPhoneSubmissions.isEmpty {
            Button { isShowing = true } label: {
                Label("Phone (\(appState.heldPhoneSubmissions.count))", systemImage: "iphone")
            }
            .buttonStyle(.bordered).controlSize(.small)
            .accessibilityIdentifier("Library.PhoneHeldButton")
            .sheet(isPresented: $isShowing) { PhoneHeldSubmissionsSheetView(isPresented: $isShowing) }
        }
    }
}

struct PhoneHeldSubmissionsSheetView: View {
    @AppContext private var appState: any LibraryAppContext
    @Binding var isPresented: Bool
    @State private var confirmProblem: String?
    @State private var noteMergeDrafts: [String: String] = [:]

    private func title(_ held: HeldPhoneSubmission) -> String {
        if let result = held.resultDetail {
            return "Result · \(result.sampleDisplayName) · \(result.definitionLabel)"
        }
        if let note = held.noteDetail {
            return "Note · \(note.sampleDisplayName)"
        }
        if let photo = held.photoDetail {
            return "Photo · \(photo.sampleUID) · \(photo.fileName)"
        }
        guard let envelope = held.envelope else {
            return "Phone submission · \(held.unifiedOperation?.kind ?? "unknown kind")"
        }
        switch envelope.kind {
        case .newSample: return "New Sample · \(envelope.batch)"
        case .addLayer: return "Add Layer · \(envelope.batch)"
        case .editGrowth: return "Edit Growth · \(envelope.batch)"
        }
    }

    private static func detailLine(_ held: HeldPhoneSubmission) -> String {
        if let photo = held.photoDetail {
            return ByteCountFormatter.string(fromByteCount: photo.byteSize, countStyle: .file)
        }
        guard let growth = held.envelope?.growth else { return "" }
        return growth.keys.sorted().map { "\($0): \(growth[$0] ?? "")" }.joined(separator: " · ")
    }

    private func formatResultValue(_ value: Double?, unit: String) -> String {
        guard let value else { return "(empty)" }
        let suffix = unit.isEmpty ? "" : " \(unit)"
        return "\(String(value))\(suffix)"
    }

    var body: some View {
        AdaptiveSheet(minWidth: 640) {
            HStack {
                Text("Phone submissions to confirm").font(AppFontScale.groupHeader)
                Spacer()
                Button { isPresented = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).font(.title3) }
                    .buttonStyle(.plain)
            }
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                if appState.heldPhoneSubmissions.isEmpty { Text("Nothing is waiting.").font(WorkbenchUIStyle.controlHintFont) }
                if let confirmProblem {
                    Text(confirmProblem).font(WorkbenchUIStyle.controlValueFont).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("PhoneHeld.Problem")
                }
                ForEach(appState.heldPhoneSubmissions) { held in
                    GroupBox {
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            Text(held.reason.message).font(WorkbenchUIStyle.controlValueFont).fixedSize(horizontal: false, vertical: true)
                            if let result = held.resultDetail {
                                Text("Sample: \(result.sampleUID) · Current: \(formatResultValue(result.currentValue, unit: result.unit)) · Phone baseline: \(formatResultValue(result.baselineValue, unit: result.phoneUnit)) · Requested: \(formatResultValue(result.requestedValue, unit: result.phoneUnit))")
                                    .font(WorkbenchUIStyle.controlHintFont)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if let note = held.noteDetail {
                                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                                    Text("Sample: \(note.sampleUID)")
                                        .font(WorkbenchUIStyle.controlHintFont)
                                    Text("Desktop current: \(note.currentNotes.isEmpty ? "(empty)" : note.currentNotes)")
                                        .font(WorkbenchUIStyle.controlHintFont)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text("Phone requested: \(note.requestedNotes.isEmpty ? "(empty)" : note.requestedNotes)")
                                        .font(WorkbenchUIStyle.controlHintFont)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if held.reason.isConfirmable {
                                        HStack(spacing: AppSpacing.md) {
                                            Button("Use Phone") {
                                                noteMergeDrafts[held.submissionId] = note.requestedNotes
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            Button("Use Desktop") {
                                                noteMergeDrafts[held.submissionId] = note.currentNotes
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                        }
                                        TextField(
                                            "Final merged note",
                                            text: Binding(
                                                get: { noteMergeDrafts[held.submissionId] ?? note.requestedNotes },
                                                set: { noteMergeDrafts[held.submissionId] = $0 }
                                            ),
                                            axis: .vertical
                                        )
                                        .textFieldStyle(.roundedBorder)
                                        .lineLimit(2...5)
                                        .accessibilityIdentifier("PhoneHeld.NoteMerge.\(held.submissionId)")
                                    }
                                }
                            } else {
                                Text(Self.detailLine(held))
                                    .font(WorkbenchUIStyle.controlHintFont)
                            }
                            HStack {
                                Spacer()
                                Button("Discard", role: .destructive) { appState.discardHeldPhoneSubmission(held) }
                                    .accessibilityIdentifier("PhoneHeld.Discard.\(held.submissionId)")
                                if held.photoDetail != nil {
                                    // A photo held because its Sample is in the Trash or gone: after restoring the Sample,
                                    // this files it now instead of at the next automatic pickup.
                                    Button("Try again now") { appState.pickUpPhoneSamples(manual: true) }
                                        .accessibilityIdentifier("PhoneHeld.Retry.\(held.submissionId)")
                                }
                                if held.reason.isConfirmable {
                                    Button("Confirm and apply") {
                                        let merged = held.noteDetail.map { noteMergeDrafts[held.submissionId] ?? $0.requestedNotes }
                                        confirmProblem = appState.confirmHeldPhoneSubmission(held, mergedNotes: merged)
                                    }
                                        .buttonStyle(.borderedProminent)
                                        .accessibilityIdentifier("PhoneHeld.Confirm.\(held.submissionId)")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(AppSpacing.md)
                    } label: { Text(title(held)).font(AppFontScale.groupHeader) }
                }
            }
        } actions: {
            HStack { Spacer(); Button("Close") { isPresented = false }.keyboardShortcut(.cancelAction) }
        }
    }
}
