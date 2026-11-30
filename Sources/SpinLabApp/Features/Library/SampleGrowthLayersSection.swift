import SwiftUI

/// Detail view of the real growth layers a Sample took part in (Library Detail, V2). Layers are derived
/// from the Batch's Growth records; nothing here is a second copy of the parameters.
struct SampleGrowthLayersSection: View {
    @Environment(SpinLabAppState.self) private var appState
    let sample: LibrarySample

    var body: some View {
        let _ = appState.library.growthRevision   // re-read after any Growth commit
        let uid = sample.sampleUID ?? sample.id
        let rules = (try? appState.growthRulesResult().get()) ?? .builtin
        if let record = appState.loadGrowthRecord(batchID: sample.batchId), record.usesGrowthContract {
            let layers = GrowthLayerPresenter.layers(forSampleUID: uid, in: record, rules: rules)
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                Text("Growth Layers").font(AppFontScale.sectionHeader)
                if layers.isEmpty {
                    Text("This sample has not taken part in any recorded growth.").font(WorkbenchUIStyle.controlHintFont)
                }
                ForEach(layers) { layer in
                    GroupBox {
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            ForEach(layer.rows) { row in
                                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.lg) {
                                    Text(row.label).font(WorkbenchUIStyle.controlLabelFont).frame(width: 190, alignment: .leading)
                                    Text(row.value).font(WorkbenchUIStyle.controlValueFont)
                                        .foregroundStyle(row.isPending ? WorkbenchUIStyle.errorColor : .primary)
                                    if let note = row.note { Text(note).font(WorkbenchUIStyle.controlHintFont) }
                                }
                            }
                            Text("\(layer.participantCount) sample\(layer.participantCount == 1 ? "" : "s") took part")
                                .font(WorkbenchUIStyle.controlHintFont)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(AppSpacing.md)
                    } label: {
                        Text("Layer \(layer.layerNumber) · \(layer.typeLabel) · \(layer.date)").font(AppFontScale.groupHeader)
                    }
                    .accessibilityIdentifier("SampleGrowth.Layer.\(layer.layerNumber)")
                }
            }
            .accessibilityIdentifier("SampleGrowth.Section")
        }
    }
}
