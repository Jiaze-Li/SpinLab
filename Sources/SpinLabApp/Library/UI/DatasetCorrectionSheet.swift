import SwiftUI

/// Task 11 P2a-2: correct the scientific information or mapping of one table dataset. The user sees
/// what is stored now, enters the change, reviews the effect and confirms; the service does the rest.
struct DatasetCorrectionSheet: View {
    @AppContext private var appState: any LibraryAppContext
    let source: AssetRecord
    let datasetID: String
    let onFinished: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var state: DatasetCorrectionState?
    @State private var workflowID = ""
    @State private var channels: Set<String> = []
    /// For the Dataset of one channel: its channel and device, the only things it can change.
    @State private var channel = ""
    @State private var device = ""
    @State private var conditionValues: [String: String] = [:]
    @State private var newConditionName = ""
    @State private var newConditionValue = ""
    @State private var profileID = ""
    @State private var preview: DatasetCorrectionPreview?
    /// One operation per reviewed request, so repeating "Apply" never corrects twice.
    @State private var operationID = ""
    @State private var confirmsSignals = false
    @State private var receipt: DatasetCorrectionReceipt?
    @State private var errorMessage: String?

    private var channelCandidates: [String] {
        ((source.originalFilename ?? "") as NSString).pathExtension.lowercased() == "dat" ? ["ch1", "ch2", "ch3"] : []
    }

    private var canApply: Bool {
        preview != nil && receipt == nil && (preview?.requiresSignalSourceConfirmation != true || confirmsSignals)
    }

    var body: some View {
        AdaptiveSheet(minWidth: 620) {
            HStack {
                Text("Correct Scientific Info")
                    .font(AppFontScale.groupHeader)
                Spacer()
            }
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                Text(source.originalFilename ?? source.id)
                    .font(.callout.monospaced())
                if let state {
                    currentSection(state)
                    if let reason = state.unavailableReason {
                        Text(reason)
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("correction.unavailable")
                    } else if receipt == nil {
                        formSection(state)
                        if let preview { reviewSection(preview) }
                    }
                }
                if let receipt {
                    Text(successText(receipt))
                        .font(.callout)
                        .accessibilityIdentifier("correction.success")
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("correction.error")
                }
            }
        } actions: {
            HStack(spacing: AppSpacing.sm) {
                Spacer()
                Button(receipt == nil ? "Cancel" : "Done") { dismiss() }
                    .accessibilityIdentifier("correction.close")
                if receipt == nil, state?.unavailableReason == nil, state != nil {
                    Button("Review Changes") { review() }
                        .disabled(profileID.isEmpty)
                        .accessibilityIdentifier("correction.review")
                    Button("Apply Correction") { apply() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canApply)
                        .accessibilityIdentifier("correction.apply")
                }
            }
        }
        .onAppear { load() }
        .onChange(of: workflowID) { _, _ in invalidateReview() }
        .onChange(of: channels) { _, _ in invalidateReview() }
        .onChange(of: channel) { _, _ in invalidateReview() }
        .onChange(of: device) { _, _ in invalidateReview() }
        .onChange(of: conditionValues) { _, _ in invalidateReview() }
        .onChange(of: newConditionName) { _, _ in invalidateReview() }
        .onChange(of: newConditionValue) { _, _ in invalidateReview() }
        .onChange(of: profileID) { _, _ in invalidateReview() }
    }

    private func currentSection(_ state: DatasetCorrectionState) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text("Now (revision \(state.revision))").font(AppFontScale.groupHeader)
            factsText(state.current)
        }
    }

    private func factsText(_ facts: CorrectionFacts) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            Text("Workflow: \(facts.workflowID ?? "not confirmed")")
            Text("Channels: \(facts.effectiveChannels?.map(\.id).joined(separator: ", ") ?? "not confirmed")")
            Text("Conditions: \(conditionText(facts.conditions))")
            Text("Mapping: \(facts.mappingIdentity)")
            ForEach(facts.columns, id: \.sourceColumnIndex) { column in
                Text("\(column.label): \(column.meaning)")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func conditionText(_ conditions: [String: ContextConditionValue]) -> String {
        conditions.isEmpty ? "none confirmed"
            : conditions.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value.value)" }.joined(separator: ", ")
    }

    private func formSection(_ state: DatasetCorrectionState) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            Text("Correct to").font(AppFontScale.groupHeader)
            if state.channelID != nil {
                channelFields
            } else {
                wholeFileFields(state)
            }
            Picker("Mapping profile", selection: $profileID) {
                Text("Choose…").tag("")
                ForEach(state.profiles) { profile in
                    Text("\(profile.displayName) (\(profile.id), \(profile.workflowID))").tag(profile.id)
                }
            }
            .accessibilityIdentifier("correction.profile")
        }
    }

    private var channelFields: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Text("This dataset is one channel of its file, so only its channel and device can be corrected.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker("Channel", selection: $channel) {
                ForEach(channelCandidates, id: \.self) { Text($0).tag($0) }
            }
            .accessibilityIdentifier("correction.datasetChannel")
            HStack(spacing: AppSpacing.sm) {
                Text("Device").font(.callout)
                TextField("Device", text: $device)
                    .accessibilityIdentifier("correction.datasetDevice")
            }
        }
    }

    private func wholeFileFields(_ state: DatasetCorrectionState) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            Picker("Workflow", selection: $workflowID) {
                Text("Keep as it is").tag("")
                ForEach(appState.workflowDefinitions) { definition in
                    Text(definition.displayName).tag(definition.id)
                }
            }
            if !channelCandidates.isEmpty {
                HStack(spacing: AppSpacing.md) {
                    Text("Channels of this Sample").font(.callout)
                    ForEach(channelCandidates, id: \.self) { channel in
                        Toggle(channel, isOn: Binding(
                            get: { channels.contains(channel) },
                            set: { isOn in if isOn { channels.insert(channel) } else { channels.remove(channel) } }
                        ))
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("correction.channel.\(channel)")
                    }
                }
            }
            ForEach(state.current.conditions.keys.sorted(), id: \.self) { key in
                HStack(spacing: AppSpacing.sm) {
                    Text(key).font(.callout)
                    TextField(key, text: Binding(
                        get: { conditionValues[key] ?? "" },
                        set: { conditionValues[key] = $0 }
                    ))
                    .accessibilityIdentifier("correction.condition.\(key)")
                }
            }
            HStack(spacing: AppSpacing.sm) {
                TextField("New condition name", text: $newConditionName)
                    .accessibilityIdentifier("correction.newConditionName")
                TextField("Value", text: $newConditionValue)
                    .accessibilityIdentifier("correction.newConditionValue")
            }
        }
    }

    private func reviewSection(_ preview: DatasetCorrectionPreview) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text("New").font(AppFontScale.groupHeader)
            factsText(preview.after)
            if !preview.columnChanges.isEmpty {
                Text("Changed columns").font(AppFontScale.groupHeader)
                ForEach(preview.columnChanges, id: \.self) { change in
                    Text(change)
                        .font(.callout)
                        .accessibilityIdentifier("correction.columnChange")
                }
            }
            Text("The same dataset gets a new revision. Live plots that use it are marked out of date. Snapshots and confirmed sample results keep their old values and are not changed; check them yourself.")
                .font(.callout)
            if preview.requiresSignalSourceConfirmation {
                Toggle("I confirm this Sample's signals come from the channels and columns listed under New", isOn: $confirmsSignals)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("correction.confirmSignals")
            }
        }
    }

    private func successText(_ receipt: DatasetCorrectionReceipt) -> String {
        let plots = receipt.staleLiveAssetIDs.count
        return "Corrected: the dataset is now revision \(receipt.revision). "
            + (plots == 0 ? "No live plot used it." : "\(plots) live plot(s) marked out of date.")
    }

    private func load() {
        switch appState.loadV2CorrectionState(sourceID: source.id, datasetID: datasetID) {
        case let .success(loaded):
            state = loaded
            channels = Set(loaded.current.effectiveChannels?.map(\.id) ?? []).intersection(channelCandidates)
            conditionValues = loaded.current.conditions.mapValues(\.value)
            channel = loaded.channelID ?? ""
            device = loaded.current.conditions[ConditionFieldCatalog.deviceID]?.value ?? ""
            profileID = loaded.profiles.contains { $0.id == loaded.current.profileID } ? loaded.current.profileID ?? "" : ""
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
    }

    private func invalidateReview() {
        preview = nil
        confirmsSignals = false
        errorMessage = nil
    }

    private func request() -> DatasetCorrectionRequest? {
        guard let state, let profile = state.profiles.first(where: { $0.id == profileID }) else { return nil }
        if let current = state.channelID {
            let typed = device.trimmingCharacters(in: .whitespacesAndNewlines)
            let changed = !typed.isEmpty && typed != state.current.conditions[ConditionFieldCatalog.deviceID]?.value
            return DatasetCorrectionRequest(
                sourceID: state.sourceID, datasetID: state.datasetID, sampleUID: state.sampleUID,
                expectedRevision: state.revision, expectedContextDigest: state.contextDigest,
                conditions: changed ? [ConditionFieldCatalog.deviceID: typed] : [:],
                effectiveChannels: channel == current ? nil : [EffectiveChannel(id: channel)],
                profileID: profile.id, profileHash: profile.contentHash
            )
        }
        var conditions = conditionValues.filter { state.current.conditions[$0.key]?.value != $0.value }
        let name = newConditionName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty || !newConditionValue.isEmpty { conditions[name] = newConditionValue }
        let currentChannels = Set(state.current.effectiveChannels?.map(\.id) ?? []).intersection(channelCandidates)
        return DatasetCorrectionRequest(
            sourceID: state.sourceID, datasetID: state.datasetID, sampleUID: state.sampleUID,
            expectedRevision: state.revision, expectedContextDigest: state.contextDigest,
            workflowID: workflowID.isEmpty ? nil : workflowID, conditions: conditions,
            effectiveChannels: channels == currentChannels ? nil : channels.sorted().map { EffectiveChannel(id: $0) },
            profileID: profile.id, profileHash: profile.contentHash
        )
    }

    private func review() {
        invalidateReview()
        guard let request = request() else { return }
        switch appState.previewV2Correction(request, fileName: source.originalFilename ?? "") {
        case let .success(result):
            preview = result
            operationID = "correct-\(UUID().uuidString)"
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
    }

    private func apply() {
        guard var request = request() else { return }
        request.confirmsSignalSourceChange = confirmsSignals
        switch appState.applyV2Correction(request, fileName: source.originalFilename ?? "", operationID: operationID) {
        case let .success(result):
            receipt = result
            errorMessage = nil
            onFinished()
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
    }
}
