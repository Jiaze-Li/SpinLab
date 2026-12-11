import SwiftUI

struct SidecarConditionConversionSheet: View {
    let plan: PendingConditionConversionPlan
    let isRunning: Bool
    let onConfirm: () -> Void
    let onDecline: () -> Void

    private var summary: SidecarConditionConversionSummary { plan.summary }

    var body: some View {
        AdaptiveSheet(minWidth: 640) {
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Text("Condition Conversion Review (#407)")
                    .font(AppFontScale.sectionTitle)
                Text("Preview computed from your migrated user Rules Book. Original sidecars are backed up under _spinlab/backups/ before any write.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                GroupBox {
                    VStack(alignment: .leading, spacing: AppSpacing.sm) {
                        Text("Overview")
                            .font(AppFontScale.groupHeader)
                        MetadataValueRow(label: "Sidecars scanned", value: "\(summary.totalSidecars)")
                        MetadataValueRow(label: "Will update", value: "\(summary.willChangeCount)")
                        MetadataValueRow(label: "Unchanged", value: "\(summary.unchangedCount)")
                        MetadataValueRow(
                            label: "Stale overrides cleared",
                            value: "\(summary.staleOverridesClearedCount) across \(summary.staleOverrideSidecarCount) files"
                        )
                        MetadataValueRow(label: "Manual overrides preserved", value: "\(summary.preservedOverrideNoticeCount)")
                        if summary.corruptCount > 0 {
                            MetadataValueRow(label: "Unreadable / skipped", value: "\(summary.corruptCount)")
                        }
                    }
                }

                if let blocker = summary.blockingReason {
                    GroupBox {
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            Text("Conversion Blocked (Migration Incomplete)")
                                .font(AppFontScale.groupHeader)
                                .foregroundStyle(.red)
                            Text(blocker)
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                    }
                } else if summary.hasUnexpectedLoss {
                    GroupBox {
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            Text("Unexpected Losses (Conversion Blocked)")
                                .font(AppFontScale.groupHeader)
                                .foregroundStyle(.red)
                            Text("The following declared conditions were present before conversion but could not be recognized. Resolve the Rules Book before converting.")
                                .font(.callout)
                                .foregroundStyle(.red)
                            transitionList(summary.unexpectedLossQuantities, tint: .red)
                            ForEach(summary.unexpectedLossExamples, id: \.self) { example in
                                Text(example)
                                    .font(.callout.monospaced())
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                } else {
                    GroupBox {
                        HStack(spacing: AppSpacing.sm) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                            Text("Unexpected losses: 0 (all declared workflow inputs preserved)")
                                .font(.callout)
                        }
                    }
                }

                if !summary.renamedQuantities.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            Text("Renamed Quantities")
                                .font(AppFontScale.groupHeader)
                            transitionList(summary.renamedQuantities)
                        }
                    }
                }

                if !summary.valueChangedQuantities.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            Text("Updated Values")
                                .font(AppFontScale.groupHeader)
                            transitionList(summary.valueChangedQuantities)
                        }
                    }
                }

                if !summary.byDesignRetiredQuantities.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            Text("Retired by Design (#407 — No Longer Read from Filename)")
                                .font(AppFontScale.groupHeader)
                            Text("These conditions are now read directly from measurement data files (e.g. 3ω current from V/R, PPMS .dat temperature/field) or retired.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            transitionList(summary.byDesignRetiredQuantities)
                        }
                    }
                }
            }
        } actions: {
            Button("Ask Later", role: .cancel) {
                onDecline()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(isRunning)

            Spacer()

            Button(isRunning ? "Converting…" : "Confirm & Convert") {
                onConfirm()
            }
            .buttonStyle(.borderedProminent)
            .disabled(summary.blockingReason != nil || summary.hasUnexpectedLoss || isRunning)
        }
    }

    @ViewBuilder
    private func transitionList(_ items: [ConditionTransitionCount], tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
                    Text("\(item.workflowID) · \(item.quantity)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tint ?? .primary)
                    Text("— \(item.detail)")
                        .font(.callout)
                        .foregroundStyle(tint ?? .secondary)
                    Spacer()
                    Text("\(item.fileCount) files")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(tint ?? .primary)
                }
            }
        }
    }
}
