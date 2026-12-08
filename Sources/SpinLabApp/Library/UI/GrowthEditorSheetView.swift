import SwiftUI

/// Add Layer (a new Growth for chosen Samples) and Edit (correct one existing Growth) share this sheet,
/// the dynamic Growth form and the one commit boundary. Add Layer appends; Edit corrects: they never blur.
struct GrowthEditorSheetView: View {
    enum Mode: Equatable {
        case addLayer
        case edit(LibraryGrowth)
    }

    @AppContext private var appState: any LibraryAppContext
    @Binding var isPresented: Bool
    let batchID: String
    let mode: Mode
    /// Samples of this Batch that can be chosen (live ones; Trash is excluded by the caller).
    let samples: [LibrarySample]
    /// Preselected Samples for Add Layer.
    var preselected: [String] = []

    @State private var growthTypeID = GrowthTypeID.pld
    @State private var inputs: [String: String] = [:]
    @State private var selected: Set<String> = []
    @State private var operationID = UUID().uuidString.lowercased()
    @State private var basedOn: LibraryGrowth?
    @State private var tailAtOpen: String?
    @State private var errorMessage: String?
    @State private var confirmation: Confirmation?
    @State private var staleFingerprint: String?

    private struct Confirmation: Identifiable {
        enum Kind { case order, participants }
        let id = UUID()
        var kind: Kind
        var message: String
    }

    private var rulesResult: Result<GrowthRules, Error> { appState.growthRulesResult() }
    private var definition: GrowthFormDefinition? {
        guard case let .success(rules) = rulesResult else { return nil }
        return appState.growthFormDefinition(typeID: growthTypeID, rules: rules)
    }
    private var isEdit: Bool { if case .edit = mode { return true } else { return false } }
    private var missingRequired: Bool {
        guard let definition else { return true }
        return definition.fields.contains { $0.isRequired && (inputs[$0.tagID] ?? "").trimmingCharacters(in: .whitespaces).isEmpty && !isEdit }
    }

    private func title(for uid: String) -> String {
        samples.first { ($0.sampleUID ?? $0.id) == uid }?.displayName ?? "Removed sample"
    }

    private var participantUIDs: [String] {
        var uids = samples.map { $0.sampleUID ?? $0.id }
        if case let .edit(growth) = mode { for uid in growth.sampleUIDs where !uids.contains(uid) { uids.append(uid) } }
        return uids
    }

    /// Participants of an existing Growth that are in Trash or deleted: shown, kept, not selectable.
    private func isLocked(_ uid: String) -> Bool {
        guard case let .edit(growth) = mode, growth.sampleUIDs.contains(uid) else { return false }
        return !samples.contains { ($0.sampleUID ?? $0.id) == uid }
    }

    var body: some View {
        AdaptiveSheet(minWidth: 760) {
            HStack {
                Text(isEdit ? "Edit Growth" : "Add Layer").font(AppFontScale.groupHeader)
                    .accessibilityIdentifier("GrowthEditor.Title")
                Spacer()
                Button { isPresented = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).font(.title3) }
                    .buttonStyle(.plain).accessibilityIdentifier("GrowthEditor.CloseButton")
            }
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.xl) {
                GroupBox {
                    VStack(alignment: .leading, spacing: AppSpacing.sm) {
                        ForEach(participantUIDs, id: \.self) { uid in
                            Toggle(title(for: uid) + (isLocked(uid) ? " (in Trash or deleted, kept)" : ""), isOn: Binding(
                                get: { selected.contains(uid) },
                                set: { if $0 { selected.insert(uid) } else { selected.remove(uid) } }))
                                .toggleStyle(.checkbox)
                                .disabled(isLocked(uid))
                                .accessibilityIdentifier("GrowthEditor.Sample.\(uid)")
                        }
                        if isEdit {
                            Text("Changing the samples here changes which samples took part in this growth. You will be asked to confirm.")
                                .font(WorkbenchUIStyle.controlHintFont)
                        } else {
                            Text("Parameters are recorded once and apply to every selected sample.")
                                .font(WorkbenchUIStyle.controlHintFont)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(AppSpacing.md)
                } label: { Text("Samples").font(AppFontScale.groupHeader) }

                GroupBox {
                    VStack(alignment: .leading, spacing: AppSpacing.md) {
                        switch rulesResult {
                        case let .failure(error):
                            Text("The Rules Book Growth configuration is invalid: \(error.localizedDescription)")
                                .font(WorkbenchUIStyle.controlValueFont).foregroundStyle(WorkbenchUIStyle.errorColor)
                        case let .success(rules):
                            HStack(spacing: AppSpacing.md) {
                                Text("Growth Type").font(WorkbenchUIStyle.controlLabelFont)
                                Picker("", selection: $growthTypeID) {
                                    ForEach(GrowthFormDefinition.availableTypes(rules: rules), id: \.id) { Text($0.label).tag($0.id) }
                                    // A type that is no longer configured stays selectable so history is never hidden.
                                    if rules.config(for: growthTypeID) == nil { Text(growthTypeID).tag(growthTypeID) }
                                }
                                .labelsHidden().fixedSize().accessibilityIdentifier("GrowthEditor.TypePicker")
                                .onChange(of: growthTypeID) { _, _ in if !isEdit { inputs = definition?.initialInputs ?? [:] } }
                            }
                            if let definition {
                                GrowthFormFieldsView(definition: definition, inputs: $inputs, idPrefix: "GrowthEditor.Field")
                            } else {
                                Text("This Growth Type is no longer configured. Its stored values stay visible in Detail.")
                                    .font(WorkbenchUIStyle.controlHintFont)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(AppSpacing.md)
                } label: { Text("Growth").font(AppFontScale.groupHeader) }

                if let errorMessage {
                    HStack(alignment: .top, spacing: AppSpacing.md) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(WorkbenchUIStyle.errorColor)
                        Text(errorMessage).font(WorkbenchUIStyle.controlValueFont).foregroundStyle(WorkbenchUIStyle.errorColor)
                            .fixedSize(horizontal: false, vertical: true)
                        if staleFingerprint != nil {
                            Button("Load current values") { reloadCurrent() }.buttonStyle(.bordered).controlSize(.small)
                                .accessibilityIdentifier("GrowthEditor.ReloadButton")
                        }
                    }
                    .padding(AppSpacing.lg)
                    .background(WorkbenchUIStyle.errorColor.opacity(0.1)).clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityIdentifier("GrowthEditor.ErrorMessage")
                }
            }
        } actions: {
            HStack {
                Button("Cancel") { isPresented = false }.keyboardShortcut(.cancelAction).accessibilityIdentifier("GrowthEditor.CancelButton")
                Spacer()
                Button(isEdit ? "Save Changes" : "Add Layer") { submit(orderAcknowledged: false, participantsConfirmed: false) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || missingRequired || definition == nil)
                    .accessibilityIdentifier("GrowthEditor.SubmitButton")
            }
        }
        .alert(item: $confirmation) { item in
            Alert(title: Text(item.kind == .order ? "Confirm growth order" : "Confirm sample change"), message: Text(item.message),
                  primaryButton: .default(Text("Confirm")) {
                      submit(orderAcknowledged: item.kind == .order, participantsConfirmed: item.kind == .participants)
                  },
                  secondaryButton: .cancel())
        }
        .onAppear(perform: setup)
    }

    private func setup() {
        switch mode {
        case .addLayer:
            selected = Set(preselected)
            tailAtOpen = appState.loadGrowthRecord(batchID: batchID)?.growths.last?.id
            inputs = definition?.initialInputs ?? [:]
        case let .edit(growth):
            basedOn = growth
            growthTypeID = growth.growthTypeId
            selected = Set(growth.sampleUIDs)
            if let definition = appState.growthFormDefinition(typeID: growth.growthTypeId, rules: (try? rulesResult.get()) ?? .builtin) {
                inputs = definition.inputs(from: growth)
            }
        }
    }

    private func reloadCurrent() {
        guard case let .edit(old) = mode,
              let current = appState.loadGrowthRecord(batchID: batchID)?.growths.first(where: { $0.id == old.id }),
              case let .success(rules) = rulesResult else { return }
        basedOn = current
        growthTypeID = current.growthTypeId
        selected = Set(current.sampleUIDs)
        inputs = appState.growthFormDefinition(typeID: current.growthTypeId, rules: rules)?.inputs(from: current) ?? [:]
        operationID = UUID().uuidString.lowercased()
        staleFingerprint = nil
        errorMessage = nil
    }

    private func submit(orderAcknowledged: Bool, participantsConfirmed: Bool) {
        errorMessage = nil
        staleFingerprint = nil
        guard case let .success(rules) = rulesResult, let definition else { return }
        let raw = definition.rawFields(from: inputs)
        switch mode {
        case .addLayer:
            let uids = participantUIDs.filter { selected.contains($0) }
            let submission = GrowthAppendSubmission(
                operationID: operationID, batchID: batchID, growthTypeID: growthTypeID, fields: raw, sampleUIDs: uids,
                origin: .interactive, orderCheck: orderAcknowledged ? .acknowledged : .observedTail(tailAtOpen))
            switch appState.appendGrowth(submission, rules: rules) {
            case .success: isPresented = false
            case let .failure(.orderUncertain(later)):
                confirmation = Confirmation(kind: .order, message: "Later growths already involve these samples (\(later.count)). Confirm that this growth really happened after them; otherwise cancel and check the order first.")
            case let .failure(error): errorMessage = error.localizedDescription
            }
        case let .edit(original):
            let base = basedOn ?? original
            // Keep the stored order of unchanged participants; new ones go to the end.
            let kept = base.sampleUIDs.filter { selected.contains($0) || isLocked($0) }
            let added = participantUIDs.filter { selected.contains($0) && !base.sampleUIDs.contains($0) }
            let submission = GrowthEditSubmission(
                operationID: operationID, batchID: batchID, growthID: base.id, basedOnFingerprint: base.fingerprint,
                growthTypeID: growthTypeID, fields: raw, sampleUIDs: kept + added,
                confirmedParticipantChange: participantsConfirmed, origin: .interactive)
            switch appState.editGrowth(submission, rules: rules) {
            case .success: isPresented = false
            case let .failure(.participantChangeNeedsConfirmation(addedUIDs, removedUIDs)):
                var lines: [String] = []
                if !addedUIDs.isEmpty { lines.append("Added: " + addedUIDs.map(title(for:)).joined(separator: ", ")) }
                if !removedUIDs.isEmpty { lines.append("Removed: " + removedUIDs.map(title(for:)).joined(separator: ", ")) }
                lines.append("Layer numbers of these samples are recalculated; measurements and results are not moved.")
                confirmation = Confirmation(kind: .participants, message: lines.joined(separator: "\n"))
            case let .failure(.staleEdit(fingerprint)):
                staleFingerprint = fingerprint
                errorMessage = GrowthCommitError.staleEdit(currentFingerprint: fingerprint).localizedDescription
            case let .failure(error): errorMessage = error.localizedDescription
            }
        }
    }
}
