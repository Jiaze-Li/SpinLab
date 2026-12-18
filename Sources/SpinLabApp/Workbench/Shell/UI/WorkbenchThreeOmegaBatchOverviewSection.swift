import SwiftUI
import SpinLabDomain

/// Compact batch-screening table inside the Measurements overview: shows 2ω and 3ω crystal-orientation
/// differences across Samples in the active scope (This Import / Historical / All) and drills directly into
/// the 3ω Workbench with only that Sample's scoped Datasets selected.
struct WorkbenchThreeOmegaBatchOverviewSection: View {
    let runtime: WorkbenchSampleWorkTrackerRuntime
    @AppContext private var appState: any WorkbenchAppContext
    @State private var isExpanded: Bool = true
    @State private var handoffMessage: String?

    var body: some View {
        let snapshot = runtime.threeOmegaOverview
        if snapshot.isShown {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                CollapsibleSectionHeader(
                    title: "2ω / 3ω Batch Screening",
                    isExpanded: $isExpanded,
                    titleFont: AppFontScale.groupHeader
                ) {
                    Text("\(snapshot.rows.count) sample(s)")
                        .font(WorkbenchUIStyle.minimumReadableFont)
                        .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
                }
                .accessibilityIdentifier("workbench.measurements.batchScreening.header")

                if isExpanded {
                    if let failure = snapshot.loadFailure {
                        loadFailureRow(failure)
                    }
                    if snapshot.scopeChoices.count > 1 {
                        scopePicker(snapshot)
                    }
                    if let handoffMessage {
                        Text(handoffMessage)
                            .font(WorkbenchUIStyle.minimumReadableFont)
                            .foregroundStyle(WorkbenchUIStyle.warningColor)
                    }
                    VStack(alignment: .leading, spacing: AppSpacing.sm) {
                        ForEach(snapshot.rows) { row in
                            sampleCard(row, activeScope: snapshot.activeScope)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, AppSpacing.sm)
        }
    }

    /// A Library that could not be read is reported, never shown as an empty screening (#586).
    private func loadFailureRow(_ failure: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
            Text(failure)
                .font(WorkbenchUIStyle.minimumReadableFont)
                .foregroundStyle(WorkbenchUIStyle.warningColor)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("workbench.measurements.batchScreening.loadFailure")
            Spacer(minLength: AppSpacing.xs)
            Button("Try Again") { runtime.refresh(userInitiated: true) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(runtime.isRefreshing)
                .accessibilityIdentifier("workbench.measurements.batchScreening.retry")
        }
    }

    private func scopePicker(_ snapshot: ThreeOmegaBatchOverview.Snapshot) -> some View {
        Picker("Batch Scope", selection: Binding(
            get: { snapshot.activeScope },
            set: { runtime.setThreeOmegaScope($0) }
        )) {
            ForEach(snapshot.scopeChoices) { choice in
                Text("\(choice.title) (\(choice.datasetCount))").tag(choice.kind)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("workbench.measurements.batchScreening.scopePicker")
    }

    private func sampleCard(
        _ row: ThreeOmegaBatchOverview.SampleRow,
        activeScope: ThreeOmegaBatchOverview.ScopeKind
    ) -> some View {
        let scopeSourceIDs: Set<String>? = activeScope == .merged ? nil : row.sourceIDs
        let scopeTitle = runtime.threeOmegaOverview.scopeChoices.first { $0.kind == activeScope }?.title ?? "All"
        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(alignment: .center, spacing: AppSpacing.sm) {
                Text(row.sampleName)
                    .font(WorkbenchUIStyle.controlLabelFont)
                    .foregroundStyle(WorkbenchUIStyle.primaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(row.deviceLabels.isEmpty ? "no device" : row.deviceLabels.joined(separator: ", "))
                    .font(WorkbenchUIStyle.minimumReadableFont)
                    .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if row.hasRepeats {
                    Text("repeats")
                        .font(WorkbenchUIStyle.minimumReadableFont)
                        .foregroundStyle(WorkbenchUIStyle.warningColor)
                        .lineLimit(1)
                }
                Spacer(minLength: AppSpacing.xs)
                Button("3ω") {
                    handoffMessage = WorkbenchSampleHandoffCoordinator(context: appState).openForSample(
                        sampleKey: row.sampleKey,
                        workflowID: WorkflowKey.threeOmega.rawValue,
                        sourceIDs: scopeSourceIDs,
                        harmonic: 3,
                        scopeLabel: scopeTitle
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("workbench.measurements.batchScreening.open3w.\(row.sampleName)")
                Button("2ω") {
                    handoffMessage = WorkbenchSampleHandoffCoordinator(context: appState).openForSample(
                        sampleKey: row.sampleKey,
                        workflowID: WorkflowKey.threeOmega.rawValue,
                        sourceIDs: scopeSourceIDs,
                        harmonic: 2,
                        scopeLabel: scopeTitle
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("workbench.measurements.batchScreening.open2w.\(row.sampleName)")
            }

            if let note = row.statusNote {
                Text(note)
                    .font(WorkbenchUIStyle.minimumReadableFont)
                    .foregroundStyle(WorkbenchUIStyle.warningColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(row.conditions) { cond in
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
                        Text("\(cond.conditionLabel) · \(cond.angleSummary)")
                            .font(WorkbenchUIStyle.minimumReadableFont)
                            .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !cond.flags.isEmpty {
                            Text(cond.flags.joined(separator: " · "))
                                .font(WorkbenchUIStyle.minimumReadableFont)
                                .foregroundStyle(WorkbenchUIStyle.warningColor)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    let rowHasRepeats = cond.threeOmegaWA.hasRepeats || cond.threeOmegaHFE.hasRepeats || cond.twoOmegaWA.hasRepeats || cond.twoOmegaHFE.hasRepeats
                    let threeOmegaHelp = [
                        deltaProvenanceHelp(cond.threeOmegaWA, label: "3ω WA"),
                        deltaProvenanceHelp(cond.threeOmegaHFE, label: "3ω HFE"),
                    ].joined(separator: "\n")
                    let twoOmegaHelp = [
                        deltaProvenanceHelp(cond.twoOmegaWA, label: "2ω WA"),
                        deltaProvenanceHelp(cond.twoOmegaHFE, label: "2ω HFE"),
                    ].joined(separator: "\n")
                    if rowHasRepeats {
                        VStack(alignment: .leading, spacing: AppSpacing.xs) {
                            Text("3ω WA \(formatDelta(cond.threeOmegaWA, rowAngles: cond.angleSummary)) / HFE \(formatDelta(cond.threeOmegaHFE, rowAngles: cond.angleSummary))")
                                .font(WorkbenchUIStyle.minimumReadableFont)
                                .foregroundStyle(WorkbenchUIStyle.primaryTextColor)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(threeOmegaHelp)
                            Text("2ω WA \(formatDelta(cond.twoOmegaWA, rowAngles: cond.angleSummary)) / HFE \(formatDelta(cond.twoOmegaHFE, rowAngles: cond.angleSummary))")
                                .font(WorkbenchUIStyle.minimumReadableFont)
                                .foregroundStyle(WorkbenchUIStyle.primaryTextColor)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(twoOmegaHelp)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.md) {
                            Text("3ω WA \(formatDelta(cond.threeOmegaWA, rowAngles: cond.angleSummary)) / HFE \(formatDelta(cond.threeOmegaHFE, rowAngles: cond.angleSummary))")
                                .font(WorkbenchUIStyle.minimumReadableFont)
                                .foregroundStyle(WorkbenchUIStyle.primaryTextColor)
                                .lineLimit(1)
                                .help(threeOmegaHelp)
                            Text("2ω WA \(formatDelta(cond.twoOmegaWA, rowAngles: cond.angleSummary)) / HFE \(formatDelta(cond.twoOmegaHFE, rowAngles: cond.angleSummary))")
                                .font(WorkbenchUIStyle.minimumReadableFont)
                                .foregroundStyle(WorkbenchUIStyle.primaryTextColor)
                                .lineLimit(1)
                                .help(twoOmegaHelp)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppSpacing.sm)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: WorkbenchUIStyle.chipCornerRadius, style: .continuous))
        .accessibilityIdentifier("workbench.measurements.batchScreening.sample.\(row.sampleName)")
    }

    private func formatDelta(_ item: ThreeOmegaBatchOverview.HarmonicDelta, rowAngles: String) -> String {
        let missingFitNote: String = {
            guard !item.missingFitAnglesDeg.isEmpty else { return "" }
            let list = item.missingFitAnglesDeg.map { String(format: "%g°", $0) }.joined(separator: ", ")
            return " [fit failed: \(list)]"
        }()
        switch item.status {
        case .unrecorded:
            return "unrecorded"
        case .unaligned:
            return "separate row"
        case .readFailed:
            return "read failed"
        case .fitFailed:
            let anglesText = item.missingFitAnglesDeg.isEmpty
                ? ""
                : " (" + item.missingFitAnglesDeg.map { String(format: "%g°", $0) }.joined(separator: ", ") + ")"
            return "fit failed\(anglesText)"
        case .singleAngle:
            let own = ThreeOmegaBatchOverview.formatAngleSummary(item.anglesDeg)
            return "n/a (\(own))\(missingFitNote)"
        case .sameAngle:
            let own = ThreeOmegaBatchOverview.formatAngleSummary(item.anglesDeg)
            return "n/a (same angle: \(own))\(missingFitNote)"
        case .repeats, .comparable:
            break
        }
        guard item.available else { return "missing" }
        let angleNote: String = {
            guard !item.anglesDeg.isEmpty else { return "" }
            let own = ThreeOmegaBatchOverview.formatAngleSummary(item.anglesDeg)
            return own == rowAngles ? "" : " (\(own))"
        }()
        if let nv = item.deltaNV {
            let fallbackTag = item.usedFallback ? " [fallback]" : ""
            return String(format: "%+.1f nV%@%@%@", nv, fallbackTag, angleNote, missingFitNote)
        }
        if !item.lowAngleValuesNV.isEmpty || !item.highAngleValuesNV.isEmpty {
            let hiText = item.highAngleValuesNV.map { String(format: "%+.1f", $0) }.joined(separator: " / ")
            let loText = item.lowAngleValuesNV.map { String(format: "%+.1f", $0) }.joined(separator: " / ")
            return "repeats [hi: \(hiText); lo: \(loText)] nV\(angleNote)\(missingFitNote)"
        }
        return "n/a\(angleNote)\(missingFitNote)"
    }

    private func deltaProvenanceHelp(_ item: ThreeOmegaBatchOverview.HarmonicDelta, label: String) -> String {
        var parts: [String] = []
        if let method = item.actualMethod {
            let fallbackSuffix = item.usedFallback ? " (fallback)" : ""
            parts.append("method: \(method.rawValue)\(fallbackSuffix)")
        } else {
            parts.append("status: \(item.status.rawValue)")
        }
        if !item.missingFitAnglesDeg.isEmpty {
            let list = item.missingFitAnglesDeg.map { String(format: "%g°", $0) }.joined(separator: ", ")
            parts.append("missing fit: \(list)")
        }
        if !item.sourceRefs.isEmpty {
            parts.append("sources: \(item.sourceRefs.sorted().joined(separator: ", "))")
        }
        return "\(label): \(parts.joined(separator: " · "))"
    }
}
