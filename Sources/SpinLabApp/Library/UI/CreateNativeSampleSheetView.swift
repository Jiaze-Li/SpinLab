import SwiftUI

/// Sheet view providing native Sample creation in the desktop Library.
/// Allows selecting an existing Batch or creating a new Batch, specifying
/// and a structured substrate (treatment, material, orientation) per sample.
struct CreateNativeSampleSheetView: View {
    @AppContext private var appState: any LibraryAppContext
    @Binding var isPresented: Bool
    var initialBatchId: String? = nil

    /// Full batch id typed when the prefix is "Other".
    @State private var newBatchId: String = ""
    @State private var newBatchPrefix: String = ""
    @State private var newBatchNumber: String = ""
    /// One row per substrate grown in this run; every row becomes its own sample in the batch.
    @State private var substrateRows: [SubstrateRow] = [SubstrateRow()]
    private let substrateChoices = NativeSampleSubstrateChoices.current()
    private static let otherTag = "__other__"
    private static let controlColumnWidth: CGFloat = 120
    @State private var noteText: String = ""
    @State private var errorMessage: String? = nil
    /// V2 Libraries: the first Growth is a dynamic form (Tag Dictionary + Growth Type), one operation per form.
    @State private var growthTypeID: String = GrowthTypeID.pld
    @State private var growthInputs: [String: String] = [:]
    @State private var growthOperationID: String = UUID().uuidString.lowercased()
    @State private var isSaving: Bool = false
    /// Fixed when the form opens so a repeated submit returns the same sample instead of creating another.
    @State private var pendingSampleUID: String = SampleIdentityRule.makeRandomUID()

    struct SubstrateRow: Identifiable, Equatable {
        let id = UUID()
        var treatmentChoice = ""
        var treatmentOther = ""
        var materialChoice = ""
        var materialOther = ""
        var orientationChoice = ""
        var orientationOther = ""
    }

    private var existingBatchIds: [String] {
        let batches = appState.library.libraryExistingGroups.values.flatMap { $0 }.map(\.batchId)
        return Array(Set(batches)).sorted { LibrarySort.compareBatch($0, $1) }
    }

    private var effectiveBatchId: String {
        if newBatchPrefix == NewBatchId.other || newBatchPrefix.isEmpty {
            return newBatchId.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return NewBatchId.compose(prefix: newBatchPrefix, number: newBatchNumber)
    }

    /// Says whether the typed batch is already in the Library, so a typo shows before it makes a new batch.
    private var batchHint: String? {
        let id = effectiveBatchId
        guard !id.isEmpty, !newBatchNumberIsInvalid else { return nil }
        return existingBatchIds.contains(id) ? "Existing batch" : "New batch"
    }

    /// The prefixes the Rules Book lists (sample identification, "starts with").
    private var batchPrefixes: [String] { BatchPrefixes.current() }

    /// A prefix is picked but the number after it is not digits yet.
    private var newBatchNumberIsInvalid: Bool {
        !newBatchPrefix.isEmpty && newBatchPrefix != NewBatchId.other
            && !newBatchNumber.isEmpty && !NewBatchId.isValidNumber(newBatchNumber)
    }

    private func resolved(_ choice: String, other: String) -> String {
        choice == Self.otherTag ? other : choice
    }

    private func resolvedSubstrate(_ row: SubstrateRow) -> NewSampleFields.Substrate {
        NewSampleFields.Substrate(
            treatment: resolved(row.treatmentChoice, other: row.treatmentOther),
            material: resolved(row.materialChoice, other: row.materialOther),
            orientation: resolved(row.orientationChoice, other: row.orientationOther)
        )
    }

    /// Composed text of the first substrate, or nil until its material and orientation are given.
    private var substrateDescription: String? {
        let first = resolvedSubstrate(substrateRows[0])
        return substrateChoices.composeDescription(
            material: first.material, orientation: first.orientation, treatment: first.treatment
        )
    }

    /// An added row must be fully filled (material and orientation) or left blank.
    private var hasHalfFilledExtraRow: Bool {
        substrateRows.dropFirst().contains { row in
            let substrate = resolvedSubstrate(row)
            return !substrate.isEmpty && substrateChoices.composeDescription(
                material: substrate.material, orientation: substrate.orientation, treatment: substrate.treatment
            ) == nil
        }
    }

    private var existingBatch: LibraryBatch? {
        let id = effectiveBatchId
        guard !id.isEmpty, !newBatchNumberIsInvalid else { return nil }
        return appState.library.libraryExistingBatchesByID[id]
    }

    private var growthRulesResult: Result<GrowthRules, Error> { appState.growthRulesResult() }
    private var growthDefinition: GrowthFormDefinition? {
        guard case let .success(rules) = growthRulesResult else { return nil }
        return appState.growthFormDefinition(typeID: growthTypeID, rules: rules)
    }
    private var growthRequiredMissing: Bool {
        guard let definition = growthDefinition else { return true }
        return definition.fields.contains { $0.isRequired && (growthInputs[$0.tagID] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private var isCreateDisabled: Bool {
        return effectiveBatchId.isEmpty || newBatchNumberIsInvalid || growthRequiredMissing
            || substrateDescription == nil || hasHalfFilledExtraRow || isSaving
    }

    var body: some View {
        AdaptiveSheet(minWidth: 920) {
            HStack {
                Text("New Sample")
                    .font(AppFontScale.groupHeader)
                    .accessibilityIdentifier("CreateSampleSheet.Title")
                Spacer()
                Button {
                    isPresented = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("CreateSampleSheet.CloseButton")
            }
        } content: {
            VStack(alignment: .leading, spacing: AppSpacing.xl) {
                // Batch and substrates share one grid: the batch sits beside the first substrate row;
                // every substrate row is its own sample in that batch.
                GroupBox {
                    VStack(alignment: .leading, spacing: AppSpacing.md) {
                        Grid(alignment: .topLeading, horizontalSpacing: AppSpacing.lg, verticalSpacing: AppSpacing.md) {
                            GridRow {
                                Text("Batch *").font(WorkbenchUIStyle.controlLabelFont).gridColumnAlignment(.leading)
                                Text("Treatment").font(WorkbenchUIStyle.controlLabelFont).gridColumnAlignment(.leading)
                                Text("Material *").font(WorkbenchUIStyle.controlLabelFont).gridColumnAlignment(.leading)
                                Text("Orientation *").font(WorkbenchUIStyle.controlLabelFont).gridColumnAlignment(.leading)
                            }
                            ForEach($substrateRows) { $row in
                                let index = substrateRows.firstIndex(where: { $0.id == row.id }) ?? 0
                                let suffix = index == 0 ? "" : ".\(index + 1)"
                                GridRow {
                                    if index == 0 {
                                        batchCell
                                    } else {
                                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                                    }
                                    substratePicker(
                                        options: substrateChoices.treatments,
                                        choice: $row.treatmentChoice, other: $row.treatmentOther,
                                        placeholder: "Default: \(substrateChoices.defaultTreatment)",
                                        representedByPlaceholder: substrateChoices.defaultTreatment,
                                        idPrefix: "CreateSampleSheet.Treatment\(suffix)")
                                    substratePicker(
                                        options: substrateChoices.materials,
                                        choice: $row.materialChoice, other: $row.materialOther,
                                        placeholder: "Select",
                                        idPrefix: "CreateSampleSheet.Material\(suffix)")
                                    substratePicker(
                                        options: substrateChoices.orientations,
                                        choice: $row.orientationChoice, other: $row.orientationOther,
                                        placeholder: "Select",
                                        idPrefix: "CreateSampleSheet.Orientation\(suffix)")
                                    if index != 0 {
                                        Button {
                                            substrateRows.removeAll { $0.id == row.id }
                                        } label: {
                                            Image(systemName: "minus.circle")
                                        }
                                        .buttonStyle(.plain)
                                        .help("Remove this substrate")
                                        .accessibilityIdentifier("CreateSampleSheet.RemoveSubstrate\(suffix)")
                                    }
                                }
                            }
                        }
                        HStack(spacing: AppSpacing.lg) {
                            Button {
                                substrateRows.append(SubstrateRow())
                            } label: {
                                Label("Add substrate", systemImage: "plus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("CreateSampleSheet.AddSubstrateButton")
                            if substrateRows.count > 1 {
                                Text("Each substrate becomes its own sample in this batch.")
                                    .font(WorkbenchUIStyle.controlHintFont)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppSpacing.md)
                } label: {
                    Text("Batch & substrate").font(AppFontScale.groupHeader)
                }

                growthContractBox

                GroupBox {
                    TextField("Optional note for this sample", text: $noteText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...5)
                        .padding(AppSpacing.md)
                        .accessibilityIdentifier("CreateSampleSheet.NoteField")
                } label: {
                    Text("Note")
                        .font(AppFontScale.groupHeader)
                }

                // Error banner if any
                if let error = errorMessage {
                    HStack(alignment: .top, spacing: AppSpacing.md) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(WorkbenchUIStyle.errorColor)
                        Text(error)
                            .font(WorkbenchUIStyle.controlValueFont)
                            .foregroundStyle(WorkbenchUIStyle.errorColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(AppSpacing.lg)
                    .background(WorkbenchUIStyle.errorColor.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityIdentifier("CreateSampleSheet.ErrorMessage")
                }
            }
        } actions: {
            HStack {
                Button("Cancel") {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("CreateSampleSheet.CancelButton")

                Spacer()

                Button("Create Sample") {
                    createSample()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isCreateDisabled)
                .accessibilityIdentifier("CreateSampleSheet.SubmitButton")
            }
        }
        .onAppear {
            setupInitialState()
            growthInputs = growthDefinition?.initialInputs ?? [:]
        }
    }

    @ViewBuilder
    private var growthContractBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                switch growthRulesResult {
                case let .failure(error):
                    Text("The Rules Book Growth configuration is invalid: \(error.localizedDescription)")
                        .font(WorkbenchUIStyle.controlValueFont).foregroundStyle(WorkbenchUIStyle.errorColor)
                case let .success(rules):
                    HStack(spacing: AppSpacing.md) {
                        Text("Growth Type").font(WorkbenchUIStyle.controlLabelFont)
                        Picker("", selection: $growthTypeID) {
                            ForEach(GrowthFormDefinition.availableTypes(rules: rules), id: \.id) { Text($0.label).tag($0.id) }
                        }
                        .labelsHidden().fixedSize()
                        .accessibilityIdentifier("CreateSampleSheet.GrowthTypePicker")
                        .onChange(of: growthTypeID) { _, _ in growthInputs = growthDefinition?.initialInputs ?? [:] }
                    }
                    if let definition = growthDefinition {
                        GrowthFormFieldsView(definition: definition, inputs: $growthInputs, idPrefix: "CreateSampleSheet.Growth")
                        if existingBatch != nil {
                            Text("This growth applies only to the samples created now; earlier growths in this batch are not changed.")
                                .font(WorkbenchUIStyle.controlHintFont)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppSpacing.md)
        } label: {
            Text("First growth").font(AppFontScale.groupHeader)
        }
    }

    private func createSampleWithGrowth() {
        guard case let .success(rules) = growthRulesResult, let definition = growthDefinition else { return }
        var fields = NewSampleFields()
        fields.batch = effectiveBatchId
        let first = resolvedSubstrate(substrateRows[0])
        fields.substrateTreatment = first.treatment
        fields.substrateMaterial = first.material
        fields.substrateOrientation = first.orientation
        fields.extraSubstrates = substrateRows.dropFirst().map(resolvedSubstrate)
        fields.note = noteText
        let drafts: [CreateNativeSampleDraft]
        switch fields.makeSubstrateOnlyDrafts(sampleUID: pendingSampleUID, choices: substrateChoices) {
        case let .success(made): drafts = made
        case let .failure(error): errorMessage = error.localizedDescription; return
        }
        isSaving = true
        defer { isSaving = false }
        let request = FirstGrowthRequest(operationID: growthOperationID, growthTypeID: growthTypeID,
                                         fields: definition.rawFields(from: growthInputs))
        switch appState.createNativeSamplesWithGrowth(drafts: drafts, growth: request, rules: rules) {
        case .success: isPresented = false
        case let .failure(error): errorMessage = error.localizedDescription
        }
    }

    /// Prefix + number (or a full id for "Other"), sized to its content, with a short existing/new note under it.
    private var batchCell: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.md) {
                Picker("Prefix", selection: $newBatchPrefix) {
                    ForEach(batchPrefixes, id: \.self) { Text($0).tag($0) }
                    Text(NewBatchId.other).tag(NewBatchId.other)
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("CreateSampleSheet.NewBatchPrefixPicker")
                if newBatchPrefix == NewBatchId.other {
                    TextField("Full id, e.g. 106/SRO1", text: $newBatchId)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: Self.controlColumnWidth)
                        .accessibilityIdentifier("CreateSampleSheet.NewBatchTextField")
                } else {
                    TextField("Number", text: $newBatchNumber)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: Self.controlColumnWidth)
                        .accessibilityIdentifier("CreateSampleSheet.NewBatchNumberField")
                }
            }
            if newBatchNumberIsInvalid {
                Text("Digits only, or choose Other.")
                    .font(WorkbenchUIStyle.controlHintFont)
                    .foregroundStyle(WorkbenchUIStyle.errorColor)
            } else if let hint = batchHint {
                Text(hint)
                    .font(WorkbenchUIStyle.controlHintFont)
                    .accessibilityIdentifier("CreateSampleSheet.BatchHint")
            }
        }
    }

    private func setupInitialState() {
        newBatchPrefix = batchPrefixes.first ?? NewBatchId.other
        let initial = (initialBatchId?.isEmpty == false) ? initialBatchId : existingBatchIds.first
        guard let initial else { return }
        if let parts = NewBatchId.split(initial, prefixes: batchPrefixes) {
            newBatchPrefix = parts.prefix
            newBatchNumber = parts.number
        } else {
            newBatchPrefix = NewBatchId.other
            newBatchId = initial
        }
    }

    @ViewBuilder
    private func substratePicker(
        options: [String],
        choice: Binding<String>,
        other: Binding<String>,
        placeholder: String,
        representedByPlaceholder: String? = nil,
        idPrefix: String
    ) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Picker("", selection: choice) {
                Text(placeholder).tag("")
                ForEach(options.filter { $0 != representedByPlaceholder }, id: \.self) { Text($0).tag($0) }
                Divider()
                Text("Other…").tag(Self.otherTag)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("\(idPrefix)Picker")
            if choice.wrappedValue == Self.otherTag {
                TextField("Type value", text: other)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("\(idPrefix)OtherTextField")
            }
        }
    }

    private func createSample() {
        guard !isSaving else { return }
        errorMessage = nil
        createSampleWithGrowth()
    }
}
