import SwiftUI

// MARK: - AHE-specific controls (Hc / R_AHE pre-persist overrides)
//
// Specific content for the shared Controls Surface (spec 06 §5, "Metric Overrides"). The
// leaf inputs below take plain values and closures; `AHEWorkspaceView` reads the store and
// supplies them (CS-28).

/// Pending override text carried back into the field when the store already holds one.
struct AHEOverrideSeed: Equatable {
    var value: String
    var reason: String
}

/// One metric's override editor: value + reason + Clear. Edit drafts live here; an empty draft
/// shows the auto-detected value / "Auto" as ordinary text and never writes it back.
struct AHEMetricOverrideInput: WorkbenchLeafInput {
    let metricLabel: String
    let valuePrompt: String
    let valueWidth: ClosedRange<CGFloat>
    let autoValue: Double?
    let pending: AHEOverrideSeed?
    /// The retained value was entered for an earlier analysis and is not saved until confirmed.
    let needsConfirmation: Bool
    let canConfirm: Bool
    let onConfirm: () -> Void
    let onEdit: (_ value: String, _ reason: String) -> Void
    let onClear: () -> Void

    @State private var valueText: String = ""
    @State private var reasonText: String = ""

    private var valueBinding: Binding<String> {
        Binding(
            get: { valueText.isEmpty ? Self.formatAuto(autoValue) : valueText },
            set: { newValue in
                guard newValue != (valueText.isEmpty ? Self.formatAuto(autoValue) : valueText) else { return }
                valueText = newValue
                onEdit(newValue, reasonText)
            }
        )
    }

    private var reasonBinding: Binding<String> {
        Binding(
            get: { reasonText.isEmpty ? (autoValue != nil ? "Auto" : "") : reasonText },
            set: { newValue in
                guard newValue != (reasonText.isEmpty ? (autoValue != nil ? "Auto" : "") : reasonText) else { return }
                reasonText = newValue
                onEdit(valueText, newValue)
            }
        )
    }

    private static func formatAuto(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(format: "%g", value)
    }

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Text(metricLabel)
                .font(WorkbenchUIStyle.controlLabelFont)
                .foregroundStyle(.secondary)
            TextField(valuePrompt, text: valueBinding)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: valueWidth.lowerBound, idealWidth: (valueWidth.lowerBound + valueWidth.upperBound) / 2, maxWidth: valueWidth.upperBound)
            TextField("Reason", text: reasonBinding)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: WorkbenchInputWidth.compact, idealWidth: WorkbenchInputWidth.standard, maxWidth: .infinity)
            if needsConfirmation {
                Button("Confirm", action: onConfirm)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!canConfirm)
            }
            if pending != nil {
                Button("Clear") {
                    valueText = ""
                    reasonText = ""
                    onClear()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .onAppear {
            if let pending {
                valueText = pending.value
                reasonText = pending.reason
            }
        }
        .onChange(of: pending) { _, new in
            if new == nil { valueText = ""; reasonText = "" }
        }
    }
}

extension AHEWorkspaceStore {
    @MainActor
    func controlsDescriptor(
        appState: any WorkbenchAppContext,
        globalPlotDefaults: Binding<[String: String]>
    ) -> WorkbenchControlsDescriptor {
        let fieldDefault = fieldDisplayUnit.symbol
        return standardControlsDescriptor(
            appState: appState,
            globalPlotDefaults: globalPlotDefaults,
            flushSource: "aheStyleChange",
            // AHE's protocol defaults report reorder state as false/nil; its real state lives
            // only in the tab render state and it is always reorderable.
            canReorderSeries: true,
            currentSeriesOrder: tabs.activeState.seriesOrder,
            axisUnits: [
                axisUnitModel(role: .x, quantity: .externalMagneticField, defaultOverride: fieldDefault),
                axisUnitModel(role: .y, quantity: .raheCombined),
            ],
            specific: controlsSpecificContent
        )
    }

    func updateDisplayUnit(
        _ candidate: String,
        for quantity: WorkbenchPhysicalQuantity,
        defaultOverride: String? = nil
    ) -> String? {
        switch displayUnitSettings.update(candidate, for: quantity, defaultOverride: defaultOverride) {
        case .failure(let error):
            return error.message
        case .success(false):
            return nil
        case .success(true):
            rerenderForStyleChange()
            return nil
        }
    }

    @MainActor
    private func axisUnitModel(
        role: PlotAxisRole,
        quantity: WorkbenchPhysicalQuantity,
        defaultOverride: String? = nil
    ) -> PlotAxisUnitModel {
        PlotAxisUnitModel(
            role: role,
            currentUnit: displayUnitSettings.unit(for: quantity, defaultOverride: defaultOverride),
            onCommit: { candidate in
                self.updateDisplayUnit(candidate, for: quantity, defaultOverride: defaultOverride)
            }
        )
    }

    /// AHE's Specific content: Metric Overrides (Hc, R_AHE).
    @MainActor
    var controlsSpecificContent: WorkbenchSpecificContent {
        let hcSeed = pendingMetricOverride.map { AHEOverrideSeed(value: String($0.proposedValue), reason: $0.reason) }
        let rAHESeed = pendingRAHEOverride.map { AHEOverrideSeed(value: String($0.proposedValue), reason: $0.reason) }
        let isMultiSample = lastExtractedMetrics.count > 1
        let hasPending = pendingMetricOverride != nil || pendingRAHEOverride != nil
        _ = candidateEpoch  // run tokens are unobserved; the epoch refreshes applicability
        let hcStale = pendingMetricOverride != nil && applicableOverride(.hc) == nil
        let raheStale = pendingRAHEOverride != nil && applicableOverride(.rAHE) == nil
        return WorkbenchSpecificContent {
            WorkbenchSpecificGroup("metricOverrides", title: "Metric Overrides") {
                if isMultiSample {
                    WorkbenchSpecificRow("unsupported") {
                        WorkbenchSpecificInput.readout("message", text: "多样本模式不支持统一 Hc/R_AHE override，请绘制单一样本后再修正。")
                    }
                } else {
                    WorkbenchSpecificRow("hc") {
                        WorkbenchSpecificInput.control("field", fills: true, AHEMetricOverrideInput(
                            metricLabel: "Hc", valuePrompt: "T", valueWidth: 56...72,
                            autoValue: lastExtractedHc, pending: hcSeed,
                            needsConfirmation: hcStale, canConfirm: canConfirmOverride,
                            onConfirm: { self.reconfirmOverride(.hc) },
                            onEdit: { self.updateHcCandidate(rawValue: $0, rawReason: $1) },
                            onClear: { self.pendingMetricOverride = nil }))
                    }
                    WorkbenchSpecificRow("rahe") {
                        WorkbenchSpecificInput.control("field", fills: true, AHEMetricOverrideInput(
                            metricLabel: "R_AHE", valuePrompt: "Ω", valueWidth: 68...88,
                            autoValue: lastExtractedRAHE, pending: rAHESeed,
                            needsConfirmation: raheStale, canConfirm: canConfirmOverride,
                            onConfirm: { self.reconfirmOverride(.rAHE) },
                            onEdit: { self.updateRAHECandidate(rawValue: $0, rawReason: $1) },
                            onClear: { self.pendingRAHEOverride = nil }))
                    }
                    if hasPending {
                        WorkbenchSpecificRow("pendingHint") {
                            WorkbenchSpecificInput.readout("message", text: !hcStale && !raheStale
                                ? "Override will be saved with this analysis."
                                : canConfirmOverride
                                    ? "Entered for an earlier analysis. Not saved until you press Confirm."
                                    : "Not saved. Run Analyze on one sample, then press Confirm.")
                        }
                    }
                }
            }
        }
    }
}
