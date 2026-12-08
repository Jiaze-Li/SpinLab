import SwiftUI

/// All Growth records of one Batch in real growth order, with Add Layer and Edit. This is the single
/// desktop place to correct or extend a Batch's growths once it has adopted the Growth contract.
struct BatchGrowthSheetView: View {
    @Environment(SpinLabAppState.self) private var appState
    @Binding var isPresented: Bool
    let batchID: String
    /// Live Samples of the Batch.
    let samples: [LibrarySample]

    @State private var record = GrowthBatchRecord(schemaVersion: nil, growths: [])
    @State private var showsAddLayer = false
    @State private var editing: LibraryGrowth?

    private var rules: GrowthRules { (try? appState.growthRulesResult().get()) ?? .builtin }

    private func names(_ growth: LibraryGrowth) -> String {
        let states = appState.growthParticipantStates(growth, batchID: batchID)
        return growth.sampleUIDs.map { uid in
            let name = samples.first { ($0.sampleUID ?? $0.id) == uid }?.displayName
            switch states[uid] {
            case .deleted: return "Deleted sample"
            case .trashed: return (name ?? uid) + " (Trash)"
            default: return name ?? uid
            }
        }.joined(separator: ", ")
    }

    var body: some View {
        AdaptiveSheet(minWidth: 760) {
            HStack {
                Text("Growth · \(batchID)").font(AppFontScale.groupHeader).accessibilityIdentifier("BatchGrowth.Title")
                Spacer()
                Button { isPresented = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).font(.title3) }
                    .buttonStyle(.plain).accessibilityIdentifier("BatchGrowth.CloseButton")
            }
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                if record.growths.isEmpty {
                    Text("No growth is recorded for this batch yet. Add Layer records one for the samples you choose.")
                        .font(WorkbenchUIStyle.controlHintFont)
                }
                ForEach(Array(record.growths.enumerated()), id: \.element.id) { index, growth in
                    let display = GrowthLayerPresenter.display(growth, layerNumber: index + 1, rules: rules)
                    GroupBox {
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            Text(names(growth)).font(WorkbenchUIStyle.controlValueFont)
                            Text(display.rows.prefix(6).map { "\($0.label): \($0.value)" }.joined(separator: " · "))
                                .font(WorkbenchUIStyle.controlHintFont)
                            HStack { Spacer(); Button("Edit") { editing = growth }.buttonStyle(.bordered).controlSize(.small)
                                .disabled(appState.library.isLibraryReadOnly)
                                .accessibilityIdentifier("BatchGrowth.Edit.\(index + 1)") }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(AppSpacing.md)
                    } label: {
                        Text("Growth \(index + 1) · \(display.typeLabel) · \(display.date)").font(AppFontScale.groupHeader)
                    }
                }
            }
        } actions: {
            HStack {
                Spacer()
                Button { showsAddLayer = true } label: { Label("Add Layer", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).disabled(appState.library.isLibraryReadOnly || samples.isEmpty)
                    .accessibilityIdentifier("BatchGrowth.AddLayerButton")
            }
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $showsAddLayer, onDismiss: reload) {
            GrowthEditorSheetView(isPresented: $showsAddLayer, batchID: batchID, mode: .addLayer, samples: samples)
        }
        .sheet(item: $editing, onDismiss: reload) { growth in
            GrowthEditorSheetView(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }),
                                  batchID: batchID, mode: .edit(growth), samples: samples)
        }
    }

    private func reload() { record = appState.loadGrowthRecord(batchID: batchID) ?? record }
}
