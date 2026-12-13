import SpinLabDomain
import SwiftUI

struct WorkflowWorkspaceResultsList<Store: WorkbenchWorkspaceProviding>: View {
    let workflowID: String
    let store: Store
    let workbench: WorkbenchFeatureStore

    @State private var collapsedBatchIDs: Set<String> = []
    @State private var collapsedSampleIDs: Set<String> = []
    @State private var collapsedDeviceIDs: Set<String> = []

    var body: some View {
        let results = workbench.searchResultsList(for: workflowID)
        let message = workbench.searchMessage(for: workflowID)
        let selectedIDs = workbench.selectedSearchResultIDs(for: workflowID)
        let isMultipleSelection = workbench.selectionMode(for: workflowID) == .multiple

        return Group {
            if results.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    if let msg = message, !msg.isEmpty {
                        Text("\(msg)  Numeric tolerance: ±\(Int(NumericUnitMap.relativeTolerance * 100))%")
                            .font(WorkbenchUIStyle.minimumReadableFont)
                            .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
                            .padding(.horizontal, AppSpacing.lg)
                            .padding(.top, AppSpacing.md)
                    }
                    ContentUnavailableView(
                        "No Results",
                        systemImage: "magnifyingglass",
                        description: Text("Run a search to find measurements.")
                    )
                    .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                let batches = WorkbenchDataPaneTree.build(from: results)
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: AppSpacing.sm) {
                        if let msg = message, !msg.isEmpty {
                            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                                Text(msg)
                                    .font(WorkbenchUIStyle.minimumReadableFont)
                                    .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
                                Text("Numeric tolerance: ±\(Int(NumericUnitMap.relativeTolerance * 100))% (min ±\(NumericUnitMap.absoluteToleranceFloor, specifier: "%.0f"))")
                                    .font(WorkbenchUIStyle.minimumReadableFont)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        ForEach(batches) { batch in
                            batchSection(
                                batch,
                                selectedIDs: selectedIDs,
                                isMultipleSelection: isMultipleSelection
                            )
                        }
                    }
                    .padding(.horizontal, AppSpacing.lg)
                    .padding(.vertical, AppSpacing.md)
                }
                .accessibilityIdentifier("workbench.dataPaneTree")
            }
        }
    }

    private func batchSection(
        _ batch: WorkbenchDataPaneTree.BatchNode,
        selectedIDs: Set<String>,
        isMultipleSelection: Bool
    ) -> some View {
        let isExpanded = Binding(
            get: { !collapsedBatchIDs.contains(batch.id) },
            set: { expanded in
                if expanded { collapsedBatchIDs.remove(batch.id) } else { collapsedBatchIDs.insert(batch.id) }
            }
        )
        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            CollapsibleSectionHeader(
                title: batch.batchLabel,
                isExpanded: isExpanded,
                titleFont: AppFontScale.groupHeader
            ) {
                Text("\(batch.totalHitCount)")
                    .font(WorkbenchUIStyle.minimumReadableFont)
                    .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
            }
            if isExpanded.wrappedValue {
                VStack(alignment: .leading, spacing: AppSpacing.sm) {
                    ForEach(batch.samples) { sample in
                        sampleSection(
                            sample,
                            selectedIDs: selectedIDs,
                            isMultipleSelection: isMultipleSelection
                        )
                    }
                }
                .padding(.leading, AppSpacing.md)
            }
        }
    }

    private func sampleSection(
        _ sample: WorkbenchDataPaneTree.SampleNode,
        selectedIDs: Set<String>,
        isMultipleSelection: Bool
    ) -> some View {
        let isExpanded = Binding(
            get: { !collapsedSampleIDs.contains(sample.id) },
            set: { expanded in
                if expanded { collapsedSampleIDs.remove(sample.id) } else { collapsedSampleIDs.insert(sample.id) }
            }
        )
        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            CollapsibleSectionHeader(
                title: sample.displayTitle,
                isExpanded: isExpanded,
                titleFont: WorkbenchUIStyle.controlLabelFont
            ) {
                Text("\(sample.allHits.count)")
                    .font(WorkbenchUIStyle.minimumReadableFont)
                    .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
            }
            if isExpanded.wrappedValue {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    if sample.showsAllDevicesRow {
                        allDevicesRow(
                            sample: sample,
                            selectedIDs: selectedIDs,
                            isMultipleSelection: isMultipleSelection
                        )
                    }
                    if sample.flattensDeviceLevel {
                        ForEach(sample.allHits) { hit in
                            hitRow(hit, isSelected: selectedIDs.contains(hit.id))
                        }
                    } else {
                        ForEach(sample.devices) { device in
                            deviceSection(device, selectedIDs: selectedIDs)
                        }
                    }
                }
                .padding(.leading, AppSpacing.md)
            }
        }
    }

    private func allDevicesRow(
        sample: WorkbenchDataPaneTree.SampleNode,
        selectedIDs: Set<String>,
        isMultipleSelection: Bool
    ) -> some View {
        let sampleHitIDs = sample.allHits.map(\.id)
        let selectedCount = sampleHitIDs.filter { selectedIDs.contains($0) }.count
        let allSelected = !sampleHitIDs.isEmpty && selectedCount == sampleHitIDs.count

        return HStack(spacing: AppSpacing.sm) {
            if isMultipleSelection {
                Image(systemName: allSelected ? "checkmark.circle.fill" : (selectedCount > 0 ? "minus.circle.fill" : "circle"))
                    .foregroundStyle(selectedCount > 0 ? Color.accentColor : Color.secondary.opacity(0.45))
                    .font(WorkbenchUIStyle.controlValueFont)
            }
            Text("All devices")
                .font(WorkbenchUIStyle.controlLabelFont)
                .foregroundStyle(WorkbenchUIStyle.primaryTextColor)
            Spacer()
            Text(selectedCount > 0 ? "\(selectedCount)/\(sampleHitIDs.count)" : "\(sampleHitIDs.count)")
                .font(WorkbenchUIStyle.minimumReadableFont)
                .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.xs)
        .background(
            allSelected ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: WorkbenchUIStyle.chipCornerRadius, style: .continuous)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard isMultipleSelection else { return }
            if allSelected {
                for id in sampleHitIDs where selectedIDs.contains(id) {
                    workbench.toggleSearchHitSelection(id, for: workflowID)
                }
            } else {
                for id in sampleHitIDs where !selectedIDs.contains(id) {
                    workbench.toggleSearchHitSelection(id, for: workflowID)
                }
            }
        }
        .accessibilityIdentifier("workbench.dataPane.allDevices.\(sample.sampleKey)")
    }

    private func deviceSection(
        _ device: WorkbenchDataPaneTree.DeviceNode,
        selectedIDs: Set<String>
    ) -> some View {
        let isExpanded = Binding(
            get: { !collapsedDeviceIDs.contains(device.id) },
            set: { expanded in
                if expanded { collapsedDeviceIDs.remove(device.id) } else { collapsedDeviceIDs.insert(device.id) }
            }
        )
        return VStack(alignment: .leading, spacing: AppSpacing.xs) {
            CollapsibleSectionHeader(
                title: device.name,
                isExpanded: isExpanded,
                titleFont: WorkbenchUIStyle.minimumReadableFont.weight(.medium)
            ) {
                Text("\(device.hits.count)")
                    .font(WorkbenchUIStyle.minimumReadableFont)
                    .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
            }
            if isExpanded.wrappedValue {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    ForEach(device.hits) { hit in
                        hitRow(hit, isSelected: selectedIDs.contains(hit.id))
                    }
                }
                .padding(.leading, AppSpacing.md)
            }
        }
    }

    private func hitRow(_ hit: WorkflowMeasurementSearchHit, isSelected: Bool) -> some View {
        WorkflowHitRow(
            hit: hit,
            isSelected: isSelected,
            numericDisplay: store.cachedSampleNumericDisplay[hit.sampleKey] ?? [:]
        ) {
            workbench.toggleSearchHitSelection(hit.id, for: workflowID)
        }
    }
}
