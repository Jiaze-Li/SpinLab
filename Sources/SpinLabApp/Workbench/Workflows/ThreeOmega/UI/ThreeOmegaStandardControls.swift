import SwiftUI
import SpinLabDomain

/// Task 11 P5b: controls that only exist for a run on standard Datasets: what α/β is missing, the device's
/// dimensions (edited into the Sample's table), and writing α/β to the Sample Result after a human confirms.
struct ThreeOmegaStandardStatusControl: WorkbenchLeafInput {
    let store: ThreeOmegaWorkspaceStore

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            if let plan = store.standardPlan {
                Text("Device \(plan.device ?? "unknown"), \(store.shownHarmonic)ω")
                    .font(WorkbenchUIStyle.controlLabelFont)
                if plan.usesOtherDeviceRT {
                    Text("The RT curve was recorded for another device of this Sample; it is used as chosen.")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(WorkbenchUIStyle.warningColor)
                }
                if !plan.blockers.isEmpty {
                    Text("α/β needs: " + plan.blockers.joined(separator: "; ") + ".")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(WorkbenchUIStyle.warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .workbenchProbed("workbench.3w.standard.blockers")
                }
            }
            if let notice = store.standardNotice {
                Text(notice).font(WorkbenchUIStyle.controlHintFont).fixedSize(horizontal: false, vertical: true)
                    .workbenchProbed("workbench.3w.standard.notice")
            }
            if let message = store.geometryEditMessage {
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
        let segment: ThreeOmegaScalingSegment
        let metric: ThreeOmegaResultMetric
        let candidate: SampleResultCandidate
    }

    var body: some View {
        _ = store.candidateEpoch
        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            if let segments = store.scalingResult?.segments, store.standardPlan != nil {
                ForEach(segments, id: \.id) { segment in
                    ForEach(ThreeOmegaResultMetric.allCases, id: \.self) { metric in
                        if let candidate = store.resultCandidate(segment: segment, metric: metric) {
                            HStack {
                                Text("\(metric.displayName) \(Int(segment.tLo.rounded()))–\(Int(segment.tHi.rounded())) K")
                                    .font(WorkbenchUIStyle.controlLabelFont)
                                Button("Write to Sample Result…") {
                                    store.resultAssignmentMessage = nil
                                    presented = Presented(segment: segment, metric: metric, candidate: candidate)
                                }
                                .buttonStyle(.bordered)
                                .workbenchProbed("workbench.assign.open.\(metric.entryName).\(Int(segment.tLo.rounded()))")
                            }
                        }
                    }
                }
            }
            if let message = store.resultAssignmentMessage {
                Text(message).font(WorkbenchUIStyle.controlHintFont).workbenchProbed("workbench.assign.status")
            }
        }
        .sheet(item: $presented) { item in
            SampleResultAssignmentSheet(
                store: store, sampleKey: item.candidate.sourceSampleKey, sampleTitle: item.candidate.sourceSampleKey,
                metricName: item.metric.displayName,
                qualifierHint: item.candidate.conditions["device"].map { "\($0)" },
                candidates: [item.candidate], onClose: { presented = nil })
        }
    }
}
