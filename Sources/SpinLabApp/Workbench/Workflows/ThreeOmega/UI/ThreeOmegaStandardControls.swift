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
                if plan.devices.count > 1 {
                    ThreeOmegaStandardDevicePicker(store: store, plan: plan)
                } else {
                    Text("Device \(plan.device ?? "unknown"), \(store.shownHarmonic)ω")
                        .font(WorkbenchUIStyle.controlLabelFont)
                }
                if !plan.blockers.isEmpty {
                    Text("α/β needs: " + plan.blockers.joined(separator: "; ") + ".")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(WorkbenchUIStyle.warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .workbenchProbed("workbench.3w.standard.blockers")
                }
                if let reuse = store.reusableDimensions {
                    let g = reuse.geometry
                    Button("Use \(reuse.deviceName)'s Dimensions (Lxx \(g.lxx.formatted()) μm, Lxy \(g.lxy.formatted()) μm, d \(g.dNm.formatted()) nm)") {
                        store.useLastDimensions()
                    }
                    .buttonStyle(.bordered)
                    .help("Writes these dimensions into this device's row of the Sample's device table")
                    .workbenchProbed("workbench.3w.standard.reuseDimensions")
                }
                if plan.isReady, let used = store.scalingResult?.dimensions, used != plan.dimensions {
                    Text("The device dimensions changed since α/β was calculated. Run Analyze again.")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(WorkbenchUIStyle.warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .workbenchProbed("workbench.3w.standard.dimensionsChanged")
                }
                if !plan.concerns.isEmpty {
                    // A doubt is the person's to judge (specs/01): α/β is computed, the doubt stays in view and is
                    // recorded with any value written from this run.
                    Text("Calculated as you chose; please check: " + plan.concerns.joined(separator: "; ") + ".")
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(WorkbenchUIStyle.warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .workbenchProbed("workbench.3w.standard.concerns")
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

/// A run over several devices plots them all; α/β is for the device picked here (its own RT and dimensions).
/// "Next device" steps through them, so a whole Sample or batch is analysed once and written device by device.
struct ThreeOmegaStandardDevicePicker: View {
    let store: ThreeOmegaWorkspaceStore
    let plan: ThreeOmegaStandardScalingPlan

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.xs) {
            Text("α/β for").font(WorkbenchUIStyle.controlLabelFont).fixedSize()
            Picker("", selection: Binding(
                get: { plan.focusKey ?? "" },
                set: { store.focusStandardDevice($0) }
            )) {
                ForEach(plan.devices, id: \.key) { choice in Text(choice.name).tag(choice.key) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .accessibilityLabel("Device for α/β")
            .workbenchProbed("workbench.3w.standard.device")
            if let next = store.nextStandardDevice {
                Button("Next Device") { store.focusStandardDevice(next.key) }
                    .buttonStyle(.bordered)
                    .help("α/β for \(next.name)")
                    .workbenchProbed("workbench.3w.standard.nextDevice")
            }
            Text("\(plan.devices.count) devices, \(store.shownHarmonic)ω")
                .font(WorkbenchUIStyle.controlHintFont).fixedSize()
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
