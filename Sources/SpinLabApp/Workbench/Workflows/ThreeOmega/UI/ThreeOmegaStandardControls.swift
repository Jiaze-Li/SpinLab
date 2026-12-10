import SwiftUI
import SpinLabDomain

/// Task 11 P5b: controls that only exist for a run on standard Datasets: what α/β is missing, the device's
/// dimensions (edited into the Sample's table), and writing α/β to the Sample Result after a human confirms.
struct ThreeOmegaStandardStatusControl: WorkbenchLeafInput {
    let store: ThreeOmegaWorkspaceStore

    var body: some View {
        _ = store.candidateEpoch   // the plan reads the device table from disk, which is not observed
        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            if let plan = store.standardPlan {
                Text("Device \(plan.device ?? "unknown"), \(store.shownHarmonic)ω")
                    .font(WorkbenchUIStyle.controlLabelFont)
                if !plan.blockers.isEmpty {
                    Text("α/β needs: " + plan.blockers.joined(separator: "; ") + ".")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(WorkbenchUIStyle.warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .workbenchProbed("workbench.3w.standard.blockers")
                }
                if plan.isReady, let used = store.scalingResult?.dimensions, used != plan.dimensions {
                    Text("The device dimensions changed since α/β was calculated. Run Analyze again.")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(WorkbenchUIStyle.warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .workbenchProbed("workbench.3w.standard.dimensionsChanged")
                }
                if !plan.unconfirmed.isEmpty {
                    Text("Please check: " + plan.unconfirmed.joined(separator: "; ") + ".")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(WorkbenchUIStyle.warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .workbenchProbed("workbench.3w.standard.concerns")
                    Button("Calculate α/β Anyway") { store.confirmStandardConcerns(plan.concerns) }
                        .buttonStyle(.bordered)
                        .workbenchProbed("workbench.3w.standard.confirm")
                } else if !plan.concerns.isEmpty {
                    Text("Confirmed by you: " + plan.concerns.joined(separator: "; ") + ".")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .fixedSize(horizontal: false, vertical: true)
                        .workbenchProbed("workbench.3w.standard.confirmed")
                }
            }
            if let notice = store.standardRun.notice {
                Text(notice).font(WorkbenchUIStyle.controlHintFont).fixedSize(horizontal: false, vertical: true)
                    .workbenchProbed("workbench.3w.standard.notice")
            }
            if let message = store.standardRun.geometryEditMessage {
                Text(message).font(WorkbenchUIStyle.controlHintFont).foregroundStyle(WorkbenchUIStyle.warningColor)
            }
        }
    }
}

struct ThreeOmegaStandardResultControl: WorkbenchLeafInput {
    let store: ThreeOmegaWorkspaceStore
    @State private var presented: Presented?

    private struct Presented: Identifiable {
        let id = UUID()
        let metric: ThreeOmegaResultMetric
        let candidate: SampleResultCandidate
    }

    var body: some View {
        _ = store.candidateEpoch
        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            if let segments = store.scalingResult?.segments, store.standardPlan != nil {
                ForEach(segments, id: \.id) { segment in
                    ForEach([ThreeOmegaResultMetric.alpha, .beta], id: \.self) { metric in
                        if let candidate = store.resultCandidate(segment: segment, metric: metric) {
                            HStack {
                                Text("\(metric.displayName) \(Int(segment.tLo.rounded()))–\(Int(segment.tHi.rounded())) K")
                                    .font(WorkbenchUIStyle.controlLabelFont)
                                Button("Write to Sample Result…") {
                                    store.standardRun.resultAssignmentMessage = nil
                                    presented = Presented(metric: metric, candidate: candidate)
                                }
                                .buttonStyle(.bordered)
                                .workbenchProbed("workbench.assign.open.\(metric.entryName).\(Int(segment.tLo.rounded()))")
                            }
                        }
                    }
                }
            }
            if let message = store.standardRun.resultAssignmentMessage {
                Text(message).font(WorkbenchUIStyle.controlHintFont).workbenchProbed("workbench.assign.status")
            }
        }
        .sheet(item: $presented) { item in
            SampleResultAssignmentSheet(
                store: store, sampleTitle: item.candidate.sourceSampleKey,
                metricName: item.metric.displayName,
                qualifierHint: item.candidate.conditions["device"], nameHints: [item.metric.entryName],
                candidates: [item.candidate], onClose: { presented = nil })
        }
    }
}
