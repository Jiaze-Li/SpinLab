import SwiftUI

/// Library's Detail-pane content. Renders the selected sample and shares
/// cross-pane state through `state` (`LibraryWorkspaceState`, owned by
/// `RootSplitView`). Disclosure flags rendered only here
/// (`isMetadataSectionExpanded`, `expandedWorkflows/Sets/Uncategorized`)
/// live on `state` rather than local `@State` because Primary's
/// interaction-state persistence effect needs to observe them.
@MainActor
struct LibraryDetailView: View {
    @AppContext var appState: any LibraryAppContext
    @Environment(\.openWindow) private var openWindow
    @Bindable var state: LibraryWorkspaceState
    let computationService = LibraryViewComputationService()
    @State private var pendingTrashSample: LibrarySample?
    @State private var pendingTrashReasons: [String] = []
    @State private var notesDraftText: String = ""

    var body: some View {
        libraryDetailColumn
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .alert(
                "Move Sample to Trash?",
                isPresented: Binding(
                    get: { pendingTrashSample != nil },
                    set: { isPresented in
                        if !isPresented {
                            pendingTrashSample = nil
                            pendingTrashReasons = []
                        }
                    }
                ),
                presenting: pendingTrashSample
            ) { sample in
                Button("Cancel", role: .cancel) {
                    pendingTrashSample = nil
                    pendingTrashReasons = []
                }
                Button("Move to Trash", role: .destructive) {
                    appState.moveSampleToTrash(sample)
                    pendingTrashSample = nil
                    pendingTrashReasons = []
                }
            } message: { sample in
                let detail = pendingTrashReasons.joined(separator: "; ")
                Text("'\(sample.displayName)' has existing data (\(detail)). Its files will remain on disk in Trash and can be restored later.")
            }
    }

    var libraryDetailColumn: some View {
        GeometryReader { proxy in
            let detailWidth = proxy.size.width
            let detailHeight = proxy.size.height
            let sectionWidth = max(detailWidth - 24, 0)
            let sectionSpacing = adaptiveDetailSectionSpacing(for: detailHeight)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: sectionSpacing) {
                    if appState.library.recomputeStaleCount > 0 {
                        RecomputeStaleBannerView(
                            staleCount: appState.library.recomputeStaleCount,
                            onDismiss: { appState.library.dismissRecomputeBanner() },
                            onViewPreview: { openRecomputeWindow() }
                        )
                    }

                    sampleDetailHeader

                    if let sample = selectedSample {
                        if isEditingSelectedSample, let draft = lib.librarySampleEditDraft {
                            let sections = makeDetailSections(for: sample)
                            let globalFirstColumnWidth = alignedFirstColumnWidth(
                                fields: sections.allFields,
                                availableWidth: sectionWidth
                            )
                            samplePrimarySection(
                                for: sample,
                                draft: draft,
                                availableWidth: sectionWidth,
                                sharedFirstColumnWidth: globalFirstColumnWidth
                            )
                            Divider()
                            editNumericSection(draft: draft)
                            Divider()
                            editMetadataSection(
                                draft: draft,
                                shownFields: sections.metadataFields,
                                availableWidth: sectionWidth,
                                sharedFirstColumnWidth: globalFirstColumnWidth
                            )
                        } else {
                            let sections = makeDetailSections(for: sample)
                            let globalFirstColumnWidth = alignedFirstColumnWidth(
                                fields: sections.allFields,
                                availableWidth: sectionWidth
                            )

                            samplePrimarySection(
                                for: sample,
                                draft: nil,
                                availableWidth: sectionWidth,
                                sharedFirstColumnWidth: globalFirstColumnWidth
                            )

                            if !selectedChangeHighlights(for: sample).isEmpty {
                                Divider()
                                Text("Pending Changes")
                                    .font(.headline)
                                pendingChangesSection(for: sample)
                            }

                            if !sections.numericFields.isEmpty {
                                Divider()
                                Text("Growth & Numeric Tags")
                                    .font(sampleDetailSectionTitleFont)
                                detailSection(
                                    fields: sections.numericFields,
                                    availableWidth: sectionWidth,
                                    sharedFirstColumnWidth: globalFirstColumnWidth
                                )
                            }

                            if appState.isV2LibraryLayout {
                                SampleGrowthLayersSection(sample: sample)
                                    .id(sample.id)
                            }

                            Divider()
                            sampleNotesSection(for: sample)

                            if appState.isV2LibraryLayout {
                                Divider()
                                SampleAttachmentsSection(sample: sample)
                                    .id(sample.id)
                            }

                            Divider()
                            SampleResultsSection(sample: sample)
                                .id(sample.id)

                            if appState.isV2LibraryLayout {
                                Divider()
                                SampleDeviceGeometrySection(sample: sample)
                                    .id(sample.id)
                                Divider()
                                LibraryV2AssetsSection(sample: sample, onMeasurementsChanged: { state.measurementRevision += 1 })
                                    .id(sample.id)
                                if case .management = lib.currentRoute {
                                    SamplePlotPane(sample: sample, measurementRevision: state.measurementRevision, readOnly: true)
                                        .id(sample.id)
                                }

                                let measurementGroups = LibraryMeasurementDataPresenter.buildDeviceGroups(
                                    from: appState.library.measurementData
                                )
                                if !measurementGroups.isEmpty {
                                    Divider()
                                    MeasurementDataSectionView(
                                        measurementData: appState.library.measurementData,
                                        conditionAliasBook: appState.library.conditionAliasBook,
                                        availableWidth: sectionWidth,
                                        onDeleteMetric: appState.library.canMutateLibraryDetailSelection ? { identityKey in
                                            appState.library.deleteMetricRecord(identityKey: identityKey)
                                        } : nil
                                    )
                                }
                            } else {
                                Divider()
                                MeasurementDataSectionView(
                                    measurementData: appState.library.measurementData,
                                    conditionAliasBook: appState.library.conditionAliasBook,
                                    availableWidth: sectionWidth,
                                    onDeleteMetric: appState.library.canMutateLibraryDetailSelection ? { identityKey in
                                        appState.library.deleteMetricRecord(identityKey: identityKey)
                                    } : nil
                                )

                                Divider()
                                LibraryMeasurementsDoneSection(
                                    measurements: sample.appliedMeasurements,
                                    measurementSets: sample.measurementSets,
                                    workflowDisplayNameByID: workflowDisplayNameByID,
                                    workflowConditionOrderByID: workflowConditionOrderByID,
                                    onDelete: appState.library.canMutateLibraryDetailSelection ? { m in appState.library.deleteAppliedMeasurement(m) } : nil,
                                    workbenchResults: appState.library.workbenchResults,
                                    measurementPlotIndex: appState.library.measurementPlotIndex,
                                    libraryRootURL: appState.library.librarySettings.rootPath.map { URL(fileURLWithPath: $0) },
                                    onDeleteChart: appState.library.canMutateLibraryDetailSelection ? { ref in _ = appState.library.deleteWorkbenchResult(ref) } : nil,
                                    onCreateSet: appState.library.canMutateLibraryDetailSelection ? { name, wf, member in appState.library.createMeasurementSet(name: name, workflow: wf, initialMember: member) } : nil,
                                    onAddToSet: appState.library.canMutateLibraryDetailSelection ? { setID, fileName in appState.library.addToMeasurementSet(setID: setID, fileName: fileName) } : nil,
                                    onRenameSet: appState.library.canMutateLibraryDetailSelection ? { setID, newName in appState.library.renameMeasurementSet(setID: setID, newName: newName) } : nil,
                                    onDeleteSet: appState.library.canMutateLibraryDetailSelection ? { setID in appState.library.deleteMeasurementSet(setID: setID) } : nil,
                                    onRemoveFromSet: appState.library.canMutateLibraryDetailSelection ? { setID, fileName in appState.library.removeFromMeasurementSet(setID: setID, fileName: fileName) } : nil,
                                    onSetWorkflowOverride: appState.library.canMutateLibraryDetailSelection ? { measurement, workflowID in appState.library.saveWorkflowOverride(measurement: measurement, workflowOverride: workflowID) } : nil,
                                    onRevertWorkflowToAuto: appState.library.canMutateLibraryDetailSelection ? { measurement in appState.library.clearWorkflowOverride(measurement: measurement) } : nil,
                                    onShowConditionDetail: { m in state.conditionDetailMeasurement = m },
                                    expandedWorkflows: $state.expandedWorkflows,
                                    expandedSets: $state.expandedSets,
                                    expandedUncategorized: $state.expandedUncategorized
                                )
                            }

                            Divider()
                            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                                CollapsibleSectionHeader(
                                    title: "Metadata",
                                    isExpanded: $state.isMetadataSectionExpanded,
                                    titleFont: sampleDetailSectionTitleFont
                                )
                                if state.isMetadataSectionExpanded {
                                    Group {
                                        if sections.metadataFields.isEmpty {
                                            Text("No metadata")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        } else {
                                            detailSection(
                                                fields: sections.metadataFields,
                                                availableWidth: sectionWidth,
                                                sharedFirstColumnWidth: globalFirstColumnWidth
                                            )
                                        }
                                    }
                                    .padding(.leading, CollapsibleSectionHeader<EmptyView>.contentIndent)
                                }
                            }
                        }
                    } else {
                        ContentUnavailableView(
                            "No Sample Selected",
                            systemImage: "tray",
                            description: Text("Select a prefix, batch, and sample to view metadata.")
                        )
                    }
                }
                .frame(minHeight: max(detailHeight - 8, 0), alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, 12)
            }
        }
        .onChange(of: appState.aheResultPersistCount) { _, _ in
            appState.library.loadWorkbenchResultsForCurrentSelection()
            appState.library.loadMeasurementDataForCurrentSelection()
        }
    }

    var lib: LibraryFeatureStore {
        appState.library
    }

    func openRecomputeWindow() {
        appState.library.openRecomputePreview()
        openWindow(id: "recompute-preview")
    }

    var selectedSample: LibrarySample? {
        state.selectedSample(appState)
    }

    var workflowDisplayNameByID: [String: String] {
        Dictionary(uniqueKeysWithValues: appState.workflowDefinitions.map { ($0.id, $0.displayName) })
    }

    var workflowConditionOrderByID: [String: [String]] {
        Dictionary(uniqueKeysWithValues: appState.workflowDefinitions.map { definition in
            (definition.id, definition.conditionFields.map(\.definitionID))
        })
    }

    @ViewBuilder
    func samplePrimarySection(
        for sample: LibrarySample,
        draft: LibrarySampleEditDraft?,
        availableWidth: CGFloat,
        sharedFirstColumnWidth: CGFloat?
    ) -> some View {
        if let firstWidth = sharedFirstColumnWidth {
            HStack(alignment: .top, spacing: 12) {
                samplePrimaryLeftColumn(for: sample)
                    .frame(width: firstWidth, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                samplePrimaryRightColumn(for: sample, draft: draft)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                samplePrimaryLeftColumn(for: sample)
                samplePrimaryRightColumn(for: sample, draft: draft)
            }
        }
    }

    @ViewBuilder
    func samplePrimaryLeftColumn(for sample: LibrarySample) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MetadataValueRow(label: "Sample", value: sample.displayName)
            MetadataValueRow(label: "Sample UID", value: sample.displaySampleUID, monospaced: true)
        }
    }

    @ViewBuilder
    func samplePrimaryRightColumn(for sample: LibrarySample, draft: LibrarySampleEditDraft?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Change Log") {
                    state.isShowingSampleChangeLog = true
                }
                .buttonStyle(.bordered)
                Spacer()
            }
        }
    }

    var sampleDetailHeader: some View {
        LibrarySampleDetailHeaderView(
            isEditingSelectedSample: isEditingSelectedSample,
            sampleEditIsDirty: lib.librarySampleEditIsDirty,
            sampleEditIsSaving: lib.librarySampleEditIsSaving,
            canEditSelectedLibrarySample: lib.canEditSelectedLibrarySample,
            sampleEditError: lib.librarySampleEditError,
            sampleEditMessage: lib.librarySampleEditMessage,
            onLoadGlobalManualLogs: {
                appState.library.loadLibraryGlobalManualLogs()
                state.isShowingGlobalManualLog = true
            },
            onLoadMetadataSyncLogs: {
                appState.library.loadLibraryMetadataSyncLogs()
                state.isShowingMetadataSyncLog = true
            },
            onCancelEdit: {
                appState.library.cancelEditingSelectedLibrarySample()
            },
            onSaveEdit: {
                appState.library.saveLibrarySampleEdits()
            },
            onBeginEdit: {
                appState.library.beginEditingSelectedDrawerSampleIfNeeded()
            },
            onDelete: {
                guard let sample = selectedSample else { return }
                switch appState.evaluateSampleEmptyCheck(sample: sample) {
                case .empty:
                    appState.moveSampleToTrash(sample)
                case .nonEmpty(let reasons):
                    pendingTrashReasons = reasons
                    pendingTrashSample = sample
                case .unreadable(let reason):
                    pendingTrashReasons = ["Unreadable sample data: \(reason)"]
                    pendingTrashSample = sample
                }
            }
        )
    }

    var isEditingSelectedSample: Bool {
        guard lib.libraryActiveSelectionSource == .drawer,
              let sample = selectedSample,
              let draft = lib.librarySampleEditDraft else {
            return false
        }
        return draft.sampleId == sample.id
    }

    @ViewBuilder
    func editNumericSection(draft: LibrarySampleEditDraft) -> some View {
        // In a V2 Library growth conditions belong to the Batch: a Sample edit cannot change what is shown for them.
        let values = draft.numericValues.filter { !appState.isV2LibraryLayout || !GrowthNumericFields.isGrowthCondition($0.key) }
        VStack(alignment: .leading, spacing: 8) {
            Text("Numeric Tags")
                .font(.headline)
            if values.isEmpty {
                Text("No numeric tags")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(values) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(entry.key)
                            .font(.callout.weight(.semibold))
                            .frame(width: 120, alignment: .leading)
                        TextField(entry.key, text: numericValueBinding(for: entry.key))
                            .textFieldStyle(.roundedBorder)
                        if !entry.unit.isEmpty {
                            Text(entry.unit)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    /// Values a Sample edit may change get a field; the others are shown as they are outside editing.
    @ViewBuilder
    func editMetadataSection(
        draft: LibrarySampleEditDraft,
        shownFields: [DetailField],
        availableWidth: CGFloat,
        sharedFirstColumnWidth: CGFloat?
    ) -> some View {
        let editable = draft.metadataValues.filter(\.isEditable)
        let editableKeys = Set(editable.map(\.key))
        let readOnlyFields = shownFields.filter { !editableKeys.contains($0.label) }
        let fields: [DetailField] = editable.map { entry in
            DetailField(label: entry.key, value: entry.value, fullWidth: computationService.isLongField(entry.value))
        }
        let rows = computationService.groupedFields(fields)
        let firstColumnWidth = computationService.sectionFirstColumnWidth(rows: rows, availableWidth: availableWidth)
        VStack(alignment: .leading, spacing: 8) {
            Text("Metadata")
                .font(.headline)
            if editable.isEmpty && readOnlyFields.isEmpty {
                Text("No metadata")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(rows.indices), id: \.self) { rowIndex in
                    let row = rows[rowIndex]
                    if row.count == 1 {
                        editMetadataFieldRow(row[0], fillWidth: true)
                    } else if let firstColumnWidth {
                        HStack(alignment: .top, spacing: 12) {
                            editMetadataFieldRow(row[0], fixedWidth: firstColumnWidth, fillWidth: false)
                            editMetadataFieldRow(row[1], fillWidth: true)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            editMetadataFieldRow(row[0], fillWidth: true)
                            editMetadataFieldRow(row[1], fillWidth: true)
                        }
                    }
                }
                if !readOnlyFields.isEmpty {
                    Text(Self.readOnlyMetadataHint(isV2Library: appState.isV2LibraryLayout, hasGrowths: appState.loadGrowthRecord(batchID: draft.batchId)?.growths.isEmpty == false))
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("LibraryDetail.ReadOnlyMetadataHint")
                    detailSection(
                        fields: readOnlyFields,
                        availableWidth: availableWidth,
                        sharedFirstColumnWidth: sharedFirstColumnWidth
                    )
                }
            }
        }
    }

    /// Says where the values are changed. A V2 Library does not take changes from the Registry.
    static func readOnlyMetadataHint(isV2Library: Bool, hasGrowths: Bool) -> String {
        guard !isV2Library || hasGrowths else {
            return "These values are shown as they were first recorded. This Batch has no Growth record, so they cannot be changed here."
        }
        return "These values cannot be changed from a Sample. " + (isV2Library
            ? "Growth values are changed with Growth on the Batch page."
            : "Growth values are changed with Edit Batch on the Batch page, other values in the Registry.")
    }

    @ViewBuilder
    func editMetadataFieldRow(_ field: DetailField, fixedWidth: CGFloat? = nil, fillWidth: Bool) -> some View {
        let row = VStack(alignment: .leading, spacing: 4) {
            Text(field.label)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(field.label, text: metadataValueBinding(for: field.label), axis: .vertical)
                .textFieldStyle(.roundedBorder)
        }
        if let fixedWidth {
            row
                .frame(width: fixedWidth, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
        } else if fillWidth {
            row
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            row
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func numericValueBinding(for key: String) -> Binding<String> {
        Binding(
            get: {
                lib.librarySampleEditDraft?
                    .numericValues
                    .first(where: { $0.key == key })?
                    .value ?? ""
            },
            set: { appState.library.updateLibrarySampleEditNumericValue(key: key, value: $0) }
        )
    }

    func metadataValueBinding(for key: String) -> Binding<String> {
        Binding(
            get: {
                lib.librarySampleEditDraft?
                    .metadataValues
                    .first(where: { $0.key == key })?
                    .value ?? ""
            },
            set: { appState.library.updateLibrarySampleEditMetadataValue(key: key, value: $0) }
        )
    }

    @ViewBuilder
    func detailSection(
        fields: [DetailField],
        availableWidth: CGFloat,
        sharedFirstColumnWidth: CGFloat?
    ) -> some View {
        let rows = computationService.groupedFields(fields)
        let sectionFirstColumnWidth = sharedFirstColumnWidth ?? computationService.sectionFirstColumnWidth(rows: rows, availableWidth: availableWidth)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows, id: \.self) { row in
                if row.count == 1 {
                    detailFieldRow(row[0], fillWidth: true)
                } else if let firstWidth = sectionFirstColumnWidth {
                    HStack(alignment: .top, spacing: 12) {
                        detailFieldRow(row[0], fixedWidth: firstWidth, fillWidth: false)
                        detailFieldRow(row[1], fillWidth: true)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        detailFieldRow(row[0], fillWidth: true)
                        detailFieldRow(row[1], fillWidth: true)
                    }
                }
            }
        }
    }

    func alignedFirstColumnWidth(fields: [DetailField], availableWidth: CGFloat) -> CGFloat? {
        computationService.alignedFirstColumnWidth(fields: fields, availableWidth: availableWidth)
    }

    @ViewBuilder
    func detailFieldRow(_ field: DetailField, fixedWidth: CGFloat? = nil, fillWidth: Bool) -> some View {
        let row = MetadataValueRow(label: field.label, value: field.value, monospaced: field.monospaced)
        if let fixedWidth {
            row
                .frame(width: fixedWidth, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
        } else if fillWidth {
            row
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            row
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func adaptiveDetailSectionSpacing(for height: CGFloat) -> CGFloat {
        computationService.adaptiveDetailSectionSpacing(for: height)
    }

    var sampleDetailSectionTitleFont: Font {
        AppFontScale.sectionHeader
    }

    @ViewBuilder
    func pendingChangesSection(for sample: LibrarySample) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(selectedChangeHighlights(for: sample)) { change in
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.yellow.opacity(0.9))
                        .frame(width: 3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(change.key)
                            .font(.caption.weight(.semibold))
                        Text(change.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.yellow.opacity(0.16))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.yellow.opacity(0.45), lineWidth: 0.8)
                )
            }
        }
    }

    func selectedChangeHighlights(for sample: LibrarySample) -> [ChangeHighlight] {
        computationService.selectedChangeHighlights(
            for: sample,
            sampleSyncChangesByID: lib.librarySampleSyncChangesByID,
            batchSyncChangesByID: lib.libraryBatchSyncChangesByID
        )
    }

    func makeDetailSections(for sample: LibrarySample) -> SampleDetailSections {
        let batch = lib.libraryExistingBatchesByID[sample.batchId]
        return computationService.makeDetailSections(for: sample, batch: batch, growths: appState.loadGrowthRecord(batchID: sample.batchId), listsLayers: true)
    }

    @ViewBuilder
    func sampleNotesSection(for sample: LibrarySample) -> some View {
        let baseline = sample.initialDisplayNotes
        let isDirty = notesDraftText != baseline
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack {
                Text("Notes")
                    .font(sampleDetailSectionTitleFont)
                Spacer()
                Button("Save Notes") {
                    _ = appState.saveSampleNotes(sample: sample, notes: notesDraftText)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!isDirty || lib.isLibraryReadOnly)
                .accessibilityIdentifier("LibraryDetail.SaveNotesButton")
            }
            TextField("Add notes for this sample...", text: $notesDraftText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(3...8)
                .disabled(lib.isLibraryReadOnly)
                .accessibilityIdentifier("LibraryDetail.NotesTextField")
        }
        .onAppear {
            notesDraftText = sample.initialDisplayNotes
        }
        .onChange(of: sample.id) { _, _ in
            notesDraftText = sample.initialDisplayNotes
        }
        .onChange(of: sample.notes) { _, _ in
            notesDraftText = sample.initialDisplayNotes
        }
    }
}
