import SwiftUI

/// Audited supplement of what a stored Source does not know yet (workflow, channels, measurement time).
/// Only unknown values can be filled; confirmed values are shown and cannot be changed here.
struct SourceContextAmendSheet: View {
    @AppContext private var appState: any LibraryAppContext
    let source: AssetRecord
    let onFinished: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var workflowID = ""
    @State private var channels: Set<String> = []
    @State private var devices: [String: String] = [:]
    @State private var known: SourceContextRecord?
    @State private var knownChannels: [EffectiveChannel]?
    /// A file with a standardized dataset changes workflow or channels only through the correction.
    @State private var scienceLocked = false
    @State private var errorMessage: String?
    @State private var setMeasuredAt = false
    @State private var measuredAtDate = Date()

    private var channelCandidates: [String] {
        ((source.originalFilename ?? "") as NSString).pathExtension.lowercased() == "dat" ? ["ch1", "ch2", "ch3"] : []
    }
    private var workflowIsKnown: Bool { known?.workflowOrigin.isScientificFact == true && known?.workflowID != nil }
    /// Only a rule/manual time is a confirmed fact; a file-modification-time guess may be corrected.
    private var measuredAtIsConfirmed: Bool {
        guard known?.measuredAt != nil, let origin = known?.measuredAtOrigin else { return false }
        return origin == .rule || origin == .manual
    }
    static let lockedNotice = "Not filled in here: this file already has a standardized dataset. For table measurements use \"Correct scientific info\" under Details."
    private var canSave: Bool {
        (!scienceLocked && !workflowIsKnown && !workflowID.isEmpty) || (!scienceLocked && knownChannels == nil && !channels.isEmpty)
            || (!measuredAtIsConfirmed && setMeasuredAt) || (!scienceLocked && !typedDevices.isEmpty && knownChannels != nil)
    }
    /// Confirmed channels of a file with several of them that still have no device.
    private var channelsWithoutDevice: [String] {
        let list = knownChannels?.map(\.id) ?? channels.sorted()
        guard list.count > 1, !scienceLocked else { return [] }
        return list.filter { id in knownChannels?.first { $0.id == id }?.device == nil }
    }
    private var typedDevices: [String: String] {
        devices.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty && channelsWithoutDevice.contains($0.key) }
    }
    /// The channels to record: newly chosen ones, or the confirmed ones with the devices just typed.
    private var amendedChannels: [EffectiveChannel]? {
        guard !scienceLocked else { return nil }
        if let knownChannels {
            guard !typedDevices.isEmpty else { return nil }
            return knownChannels.map { EffectiveChannel(id: $0.id, role: $0.role, device: $0.device ?? typedDevices[$0.id]) }
        }
        return channels.isEmpty ? nil : channels.sorted().map { EffectiveChannel(id: $0, device: typedDevices[$0]) }
    }

    var body: some View {
        AdaptiveSheet(minWidth: 520) {
            HStack {
                Text("Fill in Missing Information")
                    .font(AppFontScale.groupHeader)
                Spacer()
            }
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                Text(source.originalFilename ?? source.id)
                    .font(.callout.monospaced())
                Text("Only values that are still unknown can be filled. Each change is recorded; the stored file itself never changes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Workflow").font(AppFontScale.groupHeader)
                    if workflowIsKnown, let id = known?.workflowID {
                        Text("Confirmed: \(id)").font(.callout).foregroundStyle(.secondary)
                    } else if scienceLocked {
                        Text(Self.lockedNotice).font(.callout).foregroundStyle(.orange)
                            .accessibilityIdentifier("sourceContext.workflowLocked")
                    } else {
                        Picker("Workflow", selection: $workflowID) {
                            Text("Unknown").tag("")
                            ForEach(appState.workflowDefinitions) { definition in
                                Text(definition.displayName).tag(definition.id)
                            }
                        }
                        .labelsHidden()
                    }
                }

                if !channelCandidates.isEmpty {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        Text("Channels of this Sample").font(AppFontScale.groupHeader)
                        if let knownChannels {
                            Text("Confirmed: \(knownChannels.map(\.id).joined(separator: ", "))")
                                .font(.callout).foregroundStyle(.secondary)
                        } else if scienceLocked {
                            Text(Self.lockedNotice).font(.callout).foregroundStyle(.orange)
                                .accessibilityIdentifier("sourceContext.channelsLocked")
                        } else {
                            HStack(spacing: AppSpacing.md) {
                                ForEach(channelCandidates, id: \.self) { channel in
                                    Toggle(channel, isOn: Binding(
                                        get: { channels.contains(channel) },
                                        set: { isOn in if isOn { channels.insert(channel) } else { channels.remove(channel) } }
                                    ))
                                    .toggleStyle(.checkbox)
                                }
                            }
                        }
                    }
                }
                if !channelsWithoutDevice.isEmpty {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        Text("Device of each channel").font(AppFontScale.groupHeader)
                        ForEach(channelsWithoutDevice, id: \.self) { channel in
                            HStack(spacing: AppSpacing.sm) {
                                Text(channel).font(.callout)
                                TextField("e.g. 30deg or wafer", text: Binding(
                                    get: { devices[channel] ?? "" }, set: { devices[channel] = $0 }
                                ))
                                .accessibilityIdentifier("sourceContext.device.\(channel)")
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Measurement time").font(AppFontScale.groupHeader)
                    if measuredAtIsConfirmed, let value = known?.measuredAt {
                        Text("Confirmed: \(value)").font(.callout).foregroundStyle(.secondary)
                    } else {
                        if known?.measuredAtOrigin == .fallback, let guess = known?.measuredAt {
                            Text("Currently a guess from the file's modification time (\(guess)). The original file time stays recorded separately.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Toggle("Set the measurement time", isOn: $setMeasuredAt)
                            .toggleStyle(.checkbox)
                        if setMeasuredAt {
                            DatePicker("Measured at", selection: $measuredAtDate)
                                .labelsHidden()
                        }
                    }
                }
                if let errorMessage {
                    Text(errorMessage).font(.callout).foregroundStyle(.red)
                }
            }
        } actions: {
            HStack(spacing: AppSpacing.sm) {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                    .accessibilityIdentifier("sourceContext.save")
            }
        }
        .onAppear {
            let loaded = appState.loadV2SourceContext(sourceID: source.id)
            known = loaded.context
            knownChannels = loaded.channels
            scienceLocked = loaded.scienceLocked
            // Correcting an existing guess starts from that guess, not from "now".
            if loaded.context?.measuredAtOrigin == .fallback, let guess = loaded.context?.measuredAt,
               let date = ISO8601DateFormatter().date(from: guess) {
                measuredAtDate = date
            }
        }
    }

    private func save() {
        let changes = SourceContextAmendment(
            workflowID: workflowIsKnown || scienceLocked ? nil : (workflowID.isEmpty ? nil : workflowID),
            effectiveChannels: amendedChannels,
            measuredAt: !measuredAtIsConfirmed && setMeasuredAt ? ISO8601DateFormatter().string(from: measuredAtDate) : nil
        )
        switch appState.amendV2SourceContext(sourceID: source.id, changes: changes) {
        case .success:
            onFinished()
            dismiss()
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
    }
}
