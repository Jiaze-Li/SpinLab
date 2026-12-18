import AppKit
import SwiftUI
import SpinLabDomain

struct InboxSelectionWorkbenchPanel: View {
    let pending: SpinLabDomain.PendingImport
    let applySelected: () -> Void
    let applyAll: () -> Void
    @AppContext private var appState: any InboxAppContext
    @State private var draft = PendingImportConfirmationDraft(
        batchName: "",
        sampleName: "",
        measurementName: "",
        workflowID: "",
        conditionValues: [:],
        selectedExistingProjectName: PendingImportConfirmationDraft.noProjectOption,
        newProjectName: ""
    )
    @State private var routingDraft = PendingRoutingDraft(fileSampleKey: "", channelSampleKeyOverrides: [:])
    @State private var isPresentingTagsMissingConfirm = false
    /// Duplicate-content check per target Sample UID, computed once per selection (not in `body`).
    @State private var v2DuplicateChecks: (pendingID: UUID?, results: [String: V2DuplicateSourceCheck]) = (nil, [:])
    private var routingSnapshot: SpinLabDomain.PendingRoutingSnapshot {
        appState.pendingRoutingPreviewSnapshot(
            for: pending,
            routingDraft: routingDraft,
            sampleName: draft.sampleName
        )
    }
    private var routingPresentation: PendingRoutePresentation {
        appState.pendingRoutePresentation(
            for: pending,
            routingDraft: routingDraft,
            sampleName: draft.sampleName
        )
    }
    private var routePlan: SpinLabDomain.RoutePlan { routingSnapshot.routePlan }
    private var warnings: [PendingDisplayWarning] { routingPresentation.warningItems }
    private var visibleWarnings: [String] {
        warnings
            .map(displayText(for:))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
    private var warningDisplayValue: String? {
        guard !visibleWarnings.isEmpty else {
            return nil
        }
        if visibleWarnings.count == 1 {
            return visibleWarnings[0]
        }
        return visibleWarnings.joined(separator: "\n")
    }

    private func displayText(for warning: PendingDisplayWarning) -> String {
        guard let scopeSummary = warning.scopeSummary else {
            return warning.message
        }
        return "\(warning.message) [Scope: \(scopeSummary)]"
    }
    @ViewBuilder
    private var workflowPicker: some View {
        let definitions = appState.workflowDefinitions
        VStack(alignment: .leading, spacing: 4) {
            Text("Workflow")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("", selection: $draft.workflowID) {
                Text("—").tag("")
                ForEach(definitions) { definition in
                    Text(definition.displayName).tag(definition.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Renders condition fields starting from index 1 (index 0 is already beside Workflow).
    @ViewBuilder
    private func remainingConditionFieldRows(fields: [WorkflowConditionField]) -> some View {
        let remaining = fields.count > 1 ? Array(fields.dropFirst()) : []
        if !remaining.isEmpty {
            let rowStarts = Array(stride(from: 0, to: remaining.count, by: 2))
            ForEach(rowStarts, id: \.self) { startIndex in
                let first = remaining[startIndex]
                let second: WorkflowConditionField? = startIndex + 1 < remaining.count ? remaining[startIndex + 1] : nil
                HStack(alignment: .top, spacing: 12) {
                    conditionField(first)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let second {
                        conditionField(second)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Color.clear
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func conditionField(_ field: WorkflowConditionField) -> some View {
        let label = appState.conditionLabel(for: field.definitionID)
        EditableMetadataField(
            label: label,
            value: Binding(
                get: { draft.conditionValues[field.definitionID] ?? "" },
                set: { draft.conditionValues[field.definitionID] = $0 }
            )
        )
    }

    private var routingDraftIsDirty: Bool { appState.isRoutingDraftDirty(routingDraft, for: pending) }
    private var hasUnsavedInfoDraft: Bool { draft != appState.pendingDisplayDraft(for: pending) }
    private var channelKeys: [String] {
        routingSnapshot.scopes
            .map(\.scope)
            .filter { $0 != "file" }
    }
    private var isChannelLevelMapping: Bool {
        routingSnapshot.mode == .channelLevel
    }
    private var shouldRenderChannelMappingRows: Bool {
        isChannelLevelMapping && !channelKeys.isEmpty
    }
    private var canApplySelected: Bool {
        if appState.isV2LibraryLayout {
            return InboxArchiveApplyService.canApplyV2(
                draft: draft, isValidActiveSample: { appState.isValidActiveV2TargetSampleUID($0) }
            )
        }
        return routingSnapshot.verdict == .libraryMatched
    }
    private var canApplyAll: Bool {
        if appState.isV2LibraryLayout {
            return appState.hasAnyV2ReadyPendingImports()
        }
        return appState.hasAnyAllGoodPendingImports()
    }
    private var missingTagLabelsForDraft: [String] {
        appState.pendingMissingRequiredTagLabels(for: pending, draftOverride: draft)
    }
    private var fileTagStatusDisplay: (text: String, color: Color)? {
        guard routingSnapshot.verdict == .libraryMatched else {
            return nil
        }
        if missingTagLabelsForDraft.isEmpty {
            return ("all good", .green)
        }
        return ("tags missing", .red)
    }
    private var tagsMissingConfirmMessage: String {
        if missingTagLabelsForDraft.isEmpty {
            return "Required tags are missing. Confirm deposit?"
        }
        return "\(missingTagLabelsForDraft.joined(separator: ", ")) tag missing, confirm deposit?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    if appState.isV2LibraryLayout {
                        v2TargetDepositRows
                    } else if shouldRenderChannelMappingRows {
                        ForEach(channelKeys, id: \.self) { channel in
                            mappingRow(
                                label: "\(channel) Sample",
                                sample: Binding(
                                    get: { editableSampleForChannel(channel) },
                                    set: { setEditableSampleForChannel(channel, to: $0) }
                                ),
                                drawer: savedDrawerForChannel(channel)
                            )
                        }
                        if !routingSnapshot.unresolvedScopes.isEmpty {
                            MetadataValueRow(label: "Unresolved", value: routingSnapshot.unresolvedScopes.joined(separator: ", "))
                        }
                    } else {
                        mappingRow(
                            label: "Sample",
                            sample: Binding(
                                get: { editableSampleForFile() },
                                set: { setEditableSampleForFile(to: $0) }
                            ),
                            drawer: savedDrawerForFile()
                        )
                        MetadataValueRow(label: "Channel Info", value: fileLevelChannelInfo())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                HStack {
                    Text("Deposit Mapping")
                    Spacer()
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    let fields = appState.workflowDefinitions
                        .first(where: { $0.id == draft.workflowID })?.conditionFields ?? []
                    HStack(alignment: .top, spacing: 12) {
                        workflowPicker
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let first = fields.first {
                            conditionField(first)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Color.clear
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    remainingConditionFieldRows(fields: fields)
                    if let warningDisplayValue {
                        MetadataValueRow(label: "Warnings", value: warningDisplayValue)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                HStack(spacing: 8) {
                    Text("File Tags")
                    if let status = fileTagStatusDisplay {
                        Text(status.text)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(status.color)
                    }
                }
            }

            HStack {
                Button("Save Draft") {
                    scheduleImmediateSaveDraft()
                }
                .disabled(!routingDraftIsDirty && !hasUnsavedInfoDraft)

                Button("Revert Draft") {
                    draft = appState.pendingDisplayDraft(for: pending)
                    draft.sampleName = normalizedSampleDisplay(draft.sampleName)
                    let baseline = appState.routingDraftBaseline(for: pending)
                    appState.saveRoutingDraft(baseline, for: pending.id)
                    routingDraft = baseline
                    persistDraftState()
                    recordDraftEdit(.revert)
                }

                Button("Apply") {
                    if !missingTagLabelsForDraft.isEmpty {
                        isPresentingTagsMissingConfirm = true
                    } else {
                        scheduleImmediateApplySelected()
                    }
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canApplySelected)

                Button("Apply All") {
                    applyAll()
                }
                .disabled(!canApplyAll)
            }
        }
        .onAppear {
            restoreDraftState()
        }
        .onChange(of: pending.id) { _, _ in
            restoreDraftState()
        }
        .onChange(of: pending.parsedHints) { _, _ in
            restoreDraftState()
        }
        .onChange(of: draft) { _, _ in
            persistDraftState()
        }
        // Apply records per-target progress (stored, finished, source unavailable) in the workspace state;
        // the local draft must follow it, otherwise the next edit would write the stale progress back.
        .onChange(of: appState.applyProgressState.isRunning) { _, running in
            if !running {
                syncTargetProgressFromWorkspace()
                // A finished apply may have stored this file for a target: check again.
                Task { await loadV2DuplicateChecks() }
            }
        }
        .task(id: v2DuplicateCheckKey) { await loadV2DuplicateChecks() }
        .onChange(of: routingDraft) { _, _ in
            persistDraftState()
        }
        .confirmationDialog(
            "Tags Missing",
            isPresented: $isPresentingTagsMissingConfirm,
            titleVisibility: .visible
        ) {
            Button("Confirm") {
                scheduleImmediateApplySelected()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(tagsMissingConfirmMessage)
        }
    }

    private func syncTargetProgressFromWorkspace() {
        guard let recorded = appState.inboxWorkspace(for: pending.id)?.draft.v2Targets,
              recorded != draft.v2Targets else { return }
        draft.v2Targets = recorded
    }

    private func restoreDraftState() {
        let baseDraft = appState.pendingDisplayDraft(for: pending)
        let baseRoutingDraft = appState.routingDraft(for: pending)
        if let restored = appState.inboxWorkspace(for: pending.id) {
            draft = restored.draft
            draft.sampleName = normalizedSampleDisplay(draft.sampleName)
            routingDraft = baseRoutingDraft
            return
        }
        draft = baseDraft
        draft.sampleName = normalizedSampleDisplay(draft.sampleName)
        routingDraft = baseRoutingDraft
    }

    private func persistDraftState() {
        let existing = appState.inboxWorkspace(for: pending.id)
        appState.updateInboxWorkspace(
            InboxPendingWorkspaceState.snapshotSafe(
                draft: draft,
                editableFileContents: existing?.editableFileContents ?? "",
                hasEditableFileContents: existing?.hasEditableFileContents ?? false,
                routingDraft: nil
            ),
            for: pending.id,
            source: "inboxDraftEdit"
        )
    }

    private func commitActiveEditor() {
        let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible)
        window?.endEditing(for: nil)
        window?.makeFirstResponder(nil)
    }

    private func scheduleImmediateSaveDraft() {
        commitActiveEditor()
        Task { @MainActor in
            // Give AppKit/IME a short window to flush editor text into SwiftUI binding.
            await Task.yield()
            await Task.yield()
            try? await Task.sleep(nanoseconds: 60_000_000)
            performSaveDraft()
            recordDraftEdit(.save)
        }
    }

    private func recordDraftEdit(_ action: InboxDraftAuditRecorder.Action) {
        appState.inbox.recordDraftEdit(
            action, pending: pending, draft: draft, routingDraft: routingDraft,
            libraryRootURL: appState.library.librarySettings.rootURL
        )
    }

    private func scheduleImmediateApplySelected() {
        commitActiveEditor()
        Task { @MainActor in
            // Give AppKit/IME a short window to flush editor text into SwiftUI binding.
            await Task.yield()
            await Task.yield()
            try? await Task.sleep(nanoseconds: 60_000_000)
            performSaveDraft()
            applySelected()
        }
    }

    private struct V2DuplicateCheckKey: Equatable {
        let pendingID: UUID
        let path: String
        let sampleUIDs: [String]
    }

    private var v2DuplicateCheckKey: V2DuplicateCheckKey {
        V2DuplicateCheckKey(
            pendingID: pending.id, path: pending.sourceFilePath,
            sampleUIDs: draft.v2Targets.filter { !$0.isIngested }.map(\.sampleUID)
        )
    }

    private func loadV2DuplicateChecks() async {
        let key = v2DuplicateCheckKey
        let results = await appState.v2DuplicateSourceChecks(forFilePath: key.path, sampleUIDs: key.sampleUIDs)
        // Keep a result only while it still describes the current selection; a cancelled run whose key
        // is still current keeps its (correct) result rather than leaving the row on "Checking…".
        guard key == v2DuplicateCheckKey else { return }
        v2DuplicateChecks = (key.pendingID, results)
        clearReuseChoicesNoLongerOffered(results)
    }

    /// A "Reuse" choice stays only while the check still offers that Source; otherwise Apply would reuse
    /// a Source the user can no longer see. An `unknown` check keeps the choice and shows it.
    private func clearReuseChoicesNoLongerOffered(_ results: [String: V2DuplicateSourceCheck]) {
        for index in draft.v2Targets.indices where !draft.v2Targets[index].isIngested {
            guard let reuseID = draft.v2Targets[index].reuseSourceID else { continue }
            let stillOffered: Bool
            switch results[draft.v2Targets[index].sampleUID] {
            case .duplicate(let sources, _): stillOffered = sources.contains { $0.id == reuseID }
            case .noDuplicate: stillOffered = false
            case .unknown, nil: stillOffered = true
            }
            if !stillOffered {
                draft.v2Targets[index].reuseSourceID = nil
                draft.v2Targets[index].ingestOperationID = UUID().uuidString
            }
        }
    }

    /// Channels a PPMS `.dat` file can carry (bridge 1–3). Other containers declare none here.
    private var v2ChannelCandidates: [String] {
        (pending.fileName as NSString).pathExtension.lowercased() == "dat" ? ["ch1", "ch2", "ch3"] : []
    }

    @ViewBuilder
    private var v2TargetDepositRows: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            let batches = appState.v2ActiveSamplesByBatch
            if batches.isEmpty {
                Text("No non-trashed V2 samples with valid Sample UID found in Library.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text("Target Samples")
                    .font(AppFontScale.groupHeader)
                Text("The original file is stored once per selected Sample. Unknown workflow or channels never block storing it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if draft.v2LegacyTargetsDiscarded && draft.v2Targets.isEmpty {
                    Text("An earlier version of this draft listed several target samples. Select them again.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                ForEach(draft.v2Targets) { target in
                    v2TargetRow(target, batches: batches)
                    Divider()
                }
                Picker("Add target sample", selection: Binding(
                    get: { "" },
                    set: { uid in
                        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, !draft.v2Targets.contains(where: { $0.sampleUID == trimmed }) else { return }
                        draft.v2Targets.append(V2IngestTarget(sampleUID: trimmed))
                    }
                )) {
                    Text("Add target sample…").tag("")
                    ForEach(batches, id: \.batchId) { group in
                        ForEach(group.samples) { sample in
                            let uid = sample.sampleUID ?? sample.id
                            if !draft.v2Targets.contains(where: { $0.sampleUID == uid }) {
                                Text("\(group.batchId) / \(sample.displayName) (\(uid))").tag(uid)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func v2TargetRow(_ target: V2IngestTarget, batches: [(batchId: String, samples: [LibrarySample])]) -> some View {
        let label = batches.lazy.flatMap { group in
            group.samples.map { (uid: $0.sampleUID ?? $0.id, text: "\(group.batchId) / \($0.displayName)") }
        }.first { $0.uid == target.sampleUID }?.text ?? target.sampleUID
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(spacing: AppSpacing.sm) {
                Text(label).font(AppFontScale.groupHeader)
                Spacer()
                if target.isIngested {
                    Text(target.sourceUnavailableReason != nil ? "Stored · copy unavailable"
                        : target.conflictReason != nil ? "Stored · cannot be completed"
                        : target.standardizationFinished ? "Stored · standardization finished" : "Stored · standardization pending")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Remove") { draft.v2Targets.removeAll { $0.sampleUID == target.sampleUID } }
                }
            }
            if let reason = target.sourceUnavailableReason {
                Text("The stored copy is unavailable (\(reason)). Retrying cannot fix it.")
                    .font(.callout)
                    .foregroundStyle(.orange)
                if appState.canMoveOutOfQueue(pendingID: pending.id) {
                    Button("Move out of queue (Source is kept)") { appState.moveOutOfQueue(pendingID: pending.id) }
                }
            }
            if let reason = target.conflictReason {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("inbox.standardizeConflict")
                if appState.canMoveOutOfQueue(pendingID: pending.id) {
                    Button("Move out of queue (Source is kept)") { appState.moveOutOfQueue(pendingID: pending.id) }
                }
            }
            if !v2ChannelCandidates.isEmpty {
                HStack(spacing: AppSpacing.sm) {
                    Text("Channels of this Sample")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ForEach(v2ChannelCandidates, id: \.self) { channel in
                        Toggle(channel, isOn: Binding(
                            get: { target.effectiveChannelIDs?.contains(channel) ?? false },
                            set: { isOn in
                                guard let index = draft.v2Targets.firstIndex(where: { $0.sampleUID == target.sampleUID }),
                                      !draft.v2Targets[index].isIngested else { return }
                                var ids = Set(draft.v2Targets[index].effectiveChannelIDs ?? [])
                                if isOn { ids.insert(channel) } else { ids.remove(channel) }
                                draft.v2Targets[index].effectiveChannelIDs = ids.isEmpty ? nil : ids.sorted()
                                draft.v2Targets[index].reuseSourceID = nil
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(target.isIngested)
                    }
                    if target.effectiveChannelIDs == nil {
                        Text("not confirmed")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if draft.workflowID.lowercased() == WorkflowKey.rt.rawValue, let ids = target.effectiveChannelIDs, ids.count > 1 {
                InboxChannelDeviceFields(
                    channels: ids, disabled: target.isIngested,
                    wholePiece: draft.conditionValues[ConditionFieldCatalog.deviceID]?.lowercased() == ChannelDataset.wholePieceDevice,
                    device: { channel in
                        Binding(
                            get: { target.channelDevice(channel, hints: pending.parsedHints.channelHints) },
                            set: { value in
                                guard let index = draft.v2Targets.firstIndex(where: { $0.sampleUID == target.sampleUID }) else { return }
                                draft.v2Targets[index].setChannelDevice(value, for: channel)
                            }
                        )
                    }
                )
            }
            if !target.isIngested {
                // Results of a previously selected file never stand in for this one while it is checked.
                switch v2DuplicateChecks.pendingID == pending.id ? v2DuplicateChecks.results[target.sampleUID] : nil {
                case .duplicate(let existingSources, let hasStandardizedDataset):
                    Picker("Duplicate Content Action", selection: Binding(
                        get: { target.reuseSourceID ?? "" },
                        set: { next in
                            guard let index = draft.v2Targets.firstIndex(where: { $0.sampleUID == target.sampleUID }) else { return }
                            draft.v2Targets[index].reuseSourceID = next.isEmpty ? nil : next
                            draft.v2Targets[index].ingestOperationID = UUID().uuidString
                        }
                    )) {
                        Text("Store as a new Source").tag("")
                        ForEach(existingSources, id: \.id) { src in
                            Text("Reuse \(src.id) (\(src.originalFilename ?? "source"))").tag(src.id)
                        }
                    }
                    if hasStandardizedDataset {
                        Text("This Sample already has a dataset from this file. To change its scientific information, use \"Correct scientific info\" in the Library instead of storing it again.")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("inbox.useCorrectionHint")
                    }
                case .unknown(let reason):
                    Text("Cannot confirm whether this file is already stored for this Sample (\(reason)). Storing it may create a duplicate Source.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("inbox.duplicateCheckUnknown")
                    if let reuseID = target.reuseSourceID {
                        HStack(spacing: AppSpacing.sm) {
                            Text("Reusing \(reuseID), chosen earlier.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button("Store as a new Source instead") {
                                guard let index = draft.v2Targets.firstIndex(where: { $0.sampleUID == target.sampleUID }) else { return }
                                draft.v2Targets[index].reuseSourceID = nil
                                draft.v2Targets[index].ingestOperationID = UUID().uuidString
                            }
                        }
                    }
                case nil:
                    Text("Checking whether this file is already stored for this Sample…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                case .noDuplicate:
                    EmptyView()
                }
            }
        }
    }

    private func performSaveDraft() {
        draft.sampleName = normalizedSampleDisplay(draft.sampleName)
        var nextRoutingDraft = routingDraft
        let trimmedSample = draft.sampleName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSample.isEmpty {
            nextRoutingDraft.fileSampleKey = trimmedSample
        } else {
            nextRoutingDraft.fileSampleKey = normalizedSampleDisplay(nextRoutingDraft.fileSampleKey)
        }
        nextRoutingDraft.channelSampleKeyOverrides = nextRoutingDraft.channelSampleKeyOverrides.mapValues {
            normalizedSampleDisplay($0)
        }

        appState.saveRoutingDraft(nextRoutingDraft, for: pending.id)
        appState.refreshPendingDrawerMatches(for: [pending.id])
        routingDraft = appState.routingDraft(for: pending)
        persistDraftState()
    }

    private func editableSampleForChannel(_ channel: String) -> String {
        if let override = routingDraft.channelSampleKeyOverrides[channel], !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return displaySampleText(override)
        }
        if let sample = scopeEvaluation(channel)?.sampleId,
           !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return displaySampleText(sample)
        }
        return displaySampleText(draft.sampleName)
    }

    private func editableSampleForFile() -> String {
        let draftValue = routingDraft.fileSampleKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draftValue.isEmpty {
            return displaySampleText(draftValue)
        }
        if let sample = scopeEvaluation("file")?.sampleId,
           !sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return displaySampleText(sample)
        }
        return displaySampleText(draft.sampleName)
    }

    private func setEditableSampleForFile(to value: String) {
        let normalized = normalizedSampleDisplay(value)
        routingDraft.fileSampleKey = normalized
        // Keep draft metadata aligned for legacy consumers still reading sampleName.
        draft.sampleName = normalized
    }

    private func setEditableSampleForChannel(_ channel: String, to value: String) {
        routingDraft.channelSampleKeyOverrides[channel] = value
    }

    private func savedDrawerForFile() -> String {
        scopeEvaluation("file")?.matchedDrawer ?? "?"
    }

    private func savedDrawerForChannel(_ channel: String) -> String {
        scopeEvaluation(channel)?.matchedDrawer ?? "?"
    }

    private func fileLevelChannelInfo() -> String {
        if !pending.parsedHints.channelHints.isEmpty {
            return pending.parsedHints.channelHints.map { hint in
                let label = hint.testInfoTags.first ?? hint.tags.first ?? "test"
                return "\(hint.channel)=\(label)"
            }.joined(separator: ", ")
        }
        return "No channel-level hints"
    }

    private func scopeEvaluation(_ scope: String) -> SpinLabDomain.RoutingScopeEvaluation? {
        routingSnapshot.scopes.first(where: { $0.scope == scope })
    }

    private func normalizedSampleDisplay(_ sample: String) -> String {
        // Keep entered sample text as-is (except trim); matching/apply now rely on canonical sampleId, not display reformatting.
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed
    }

    private func displaySampleText(_ rawSample: String) -> String {
        let trimmed = rawSample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ""
        }

        guard let descriptor = SampleSemanticDescriptor.fromSampleKey(trimmed) else {
            return trimmed
        }
        guard let batch = descriptor.batch else {
            return trimmed
        }

        var components: [String] = [batch]
        let processing = descriptor.processingTokens
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare("UNKNOWN") != .orderedSame }
            .sorted()
        components.append(contentsOf: processing)
        if let material = descriptor.material,
           material.caseInsensitiveCompare("UNKNOWN") != .orderedSame {
            components.append(material)
        }
        if let orientation = descriptor.orientation,
           orientation.caseInsensitiveCompare("UNKNOWN") != .orderedSame {
            components.append(orientation)
        }
        return components.joined(separator: " ")
    }

    @ViewBuilder
    private func mappingRow(label: String, sample: Binding<String>, drawer: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 10) {
                EditableMetadataField(label: label, value: sample)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)

                drawerChip(drawer)
            }
            VStack(alignment: .leading, spacing: 8) {
                EditableMetadataField(label: label, value: sample)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    drawerChip(drawer)
                }
            }
        }
    }

    @ViewBuilder
    private func drawerChip(_ drawer: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Drawer")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(drawer)
                .font(.body.weight(.semibold))
                .foregroundStyle(drawer == "?" ? .orange : .primary)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 92, maxWidth: 180, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
    }

}
