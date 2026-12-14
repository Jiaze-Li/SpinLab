import SwiftUI

struct LibraryV2AssetsSection: View {
    @AppContext private var appState: any LibraryAppContext
    let sample: LibrarySample

    @State private var sourceGroups: [SampleSourceGroup] = []
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var loadedAFMByDatasetID: [String: Result<LoadedDataset<CanonicalAFMDataset>, Error>] = [:]
    @State private var expandedSourceIDs: Set<String> = []
    @State private var confirmationContext: DeletionConfirmationContext?
    @State private var reloadToken = 0
    @State private var plots: [FormalPlotSummary] = []
    @State private var showsAutoPlotPreset = false
    @State private var showsThreeOmegaAutoPlotPreset = false
    @State private var sourceStatuses: [String: SourceStatusSummary] = [:]
    @State private var amendingSource: AssetRecord?
    @State private var correctingDataset: DatasetCorrectionTarget?
    @State private var correctionStates: [String: DatasetCorrectionState] = [:]
    /// Applicable mappings of files refused because more than one applies.
    @State private var mappingChoices: [String: [CorrectionProfileChoice]] = [:]
    @State private var busySourceIDs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.sm) {
                Text("Measurements")
                    .font(AppFontScale.sectionHeader)
                Spacer()
                Menu("Auto Plot") {
                    Button("AFM…") { showsAutoPlotPreset = true }
                        .accessibilityIdentifier("library.autoPlotPreset")
                    Button("3ω…") { showsThreeOmegaAutoPlotPreset = true }
                        .accessibilityIdentifier("library.autoPlotPreset3w")
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("library.autoPlotMenu")
                Button("Refresh") {
                    reloadToken += 1
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let loadError {
                Text(loadError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if let actionError {
                Text(actionError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if loadError == nil && sourceGroups.isEmpty {
                Text("No measurements recorded for this sample.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sourceGroups, id: \.source.id) { group in
                    sourceGroupCard(group)
                }
            }

            plotsSection
        }
        .onAppear { reloadAssets() }
        .onChange(of: sample.id) { _, _ in reloadAssets() }
        .onChange(of: reloadToken) { _, _ in reloadAssets() }
        .sheet(item: $confirmationContext) { context in
            LibraryDeletionConfirmationSheet(context: context)
        }
        .sheet(item: $amendingSource) { source in
            SourceContextAmendSheet(source: source) { reloadToken += 1 }
        }
        .sheet(item: $correctingDataset) { target in
            DatasetCorrectionSheet(source: target.source, datasetID: target.datasetID) { reloadToken += 1 }
        }
        .sheet(isPresented: $showsAutoPlotPreset) {
            AFMAutoPlotPresetSheet(isPresented: $showsAutoPlotPreset)
        }
        .sheet(isPresented: $showsThreeOmegaAutoPlotPreset) {
            ThreeOmegaAutoPlotPresetSheet(isPresented: $showsThreeOmegaAutoPlotPreset)
        }
        .onChange(of: appState.autoPlotReportVersion) { _, _ in reloadToken += 1 }
    }

    // MARK: Plots

    @ViewBuilder
    private var plotsSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Text("Plots")
                .font(AppFontScale.sectionHeader)
            if plots.isEmpty {
                Text("No saved plots for this sample. Save one from the AFM Workbench.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(plots) { plot in
                    plotRow(plot)
                }
            }
        }
        .padding(.top, AppSpacing.md)
    }

    private func plotRow(_ plot: FormalPlotSummary) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: AppSpacing.md) {
                FormalPlotThumbnail(plotID: plot.plotID, size: 72)
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    HStack(spacing: AppSpacing.sm) {
                        Text(plot.title).font(AppFontScale.groupHeader)
                        Text(plot.isStale ? "Out of date" : "Current")
                            .font(.callout)
                            .foregroundStyle(plot.isStale ? .orange : .secondary)
                    }
                    Text(FormalPlotText.detail(plot)).font(.callout).foregroundStyle(.secondary)
                    Text(FormalPlotText.savedAt(plot)).font(.callout).foregroundStyle(.secondary)
                    if plot.inputSet == nil {
                        Text("This plot's record is damaged and cannot be opened or replaced.")
                            .font(.callout).foregroundStyle(.red)
                    }
                    if plot.isStale {
                        Text("The data changed after this plot was saved. Open it and save to update.")
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: AppSpacing.xs) {
                    if plot.inputSet != nil {
                        Button("Open") { openPlot(plot) }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("libraryPlot.open")
                        Button("Export PDF") { exportPlot(plot) }
                            .buttonStyle(.borderless)
                    }
                    if appState.library.canMutateLibraryDetailSelection {
                        Button("Delete Plot", role: .destructive) { beginDeletePlot(plot) }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("libraryPlot.delete")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func openPlot(_ plot: FormalPlotSummary) {
        actionError = appState.openFormalPlotInWorkbench(plotID: plot.plotID)
    }

    private func exportPlot(_ plot: FormalPlotSummary) {
        actionError = appState.exportFormalPlotPDF(plotID: plot.plotID, suggestedName: plot.title)
    }

    private func beginDeletePlot(_ plot: FormalPlotSummary) {
        actionError = nil
        switch appState.planFormalPlotDeletion(plotID: plot.plotID) {
        case let .success(plan):
            confirmationContext = DeletionConfirmationContext(
                kind: .plot(title: plot.title, plan: plan),
                onConfirm: {
                    switch appState.commitFormalPlotDeletion(plotID: plot.plotID, plan: plan) {
                    case .success: reloadToken += 1
                    case let .failure(error): actionError = error.localizedDescription
                    }
                },
                onCancel: {}
            )
        case let .failure(error):
            actionError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func sourceGroupCard(_ group: SampleSourceGroup) -> some View {
        let title = displayTitle(for: group.source)
        let workflowLabel = friendlyWorkflowLabel(for: group.source)
        let isExpanded = Binding(
            get: { expandedSourceIDs.contains(group.source.id) },
            set: { expanded in
                if expanded {
                    expandedSourceIDs.insert(group.source.id)
                } else {
                    expandedSourceIDs.remove(group.source.id)
                }
            }
        )

        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                HStack(alignment: .center, spacing: AppSpacing.sm) {
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        HStack(spacing: AppSpacing.sm) {
                            Text(title)
                                .font(AppFontScale.groupHeader)
                            Text(workflowLabel)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }

                        if let summary = primarySummary(for: group) {
                            Text(summary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if appState.library.canMutateLibraryDetailSelection {
                        Button(role: .destructive) {
                            beginDeleteSource(group)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.red)
                        .accessibilityLabel("Delete measurement \(title)")
                    }
                }

                sourceStatusRow(for: group)

                if let issue = sourceOrDatasetIssue(for: group) {
                    Text(issue)
                        .font(.callout)
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    CollapsibleSectionHeader(
                        title: "Details",
                        isExpanded: isExpanded,
                        titleFont: .callout.weight(.medium)
                    )
                    .focusEffectDisabled()

                    if expandedSourceIDs.contains(group.source.id) {
                        VStack(alignment: .leading, spacing: AppSpacing.sm) {
                            Grid(alignment: .leading, horizontalSpacing: AppSpacing.lg, verticalSpacing: AppSpacing.xs) {
                                detailRow("Source ID", group.source.id, monospaced: true)
                                detailRow("Source format", group.source.format, monospaced: true)
                                if let filename = group.source.originalFilename, !filename.isEmpty {
                                    detailRow("Original file", filename, monospaced: false)
                                }
                            }

                            if let root = appState.v2LibraryRootURL, !group.source.storageRelPath.isEmpty {
                                Button("Show stored copy in Finder") {
                                    let dir = root.appending(path: group.source.storageRelPath, directoryHint: .isDirectory)
                                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("library.revealSource")
                            }

                            if group.datasets.isEmpty {
                                Text("No standardized datasets registered for this source.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(group.datasets, id: \.id) { dataset in
                                    datasetDetailBlock(dataset, source: group.source, canDeleteIndividually: group.datasets.count > 1, sourceTitle: title)
                                }
                            }
                        }
                        .padding(.leading, AppSpacing.xl)
                        .padding(.top, AppSpacing.xs)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Source status (stored / standardized / refused) — three separate facts

    @ViewBuilder
    private func sourceStatusRow(for group: SampleSourceGroup) -> some View {
        if let status = sourceStatuses[group.source.id] {
            if status.datasetCount > 0, needsScienceContext(status, source: group.source) {
                Text("Missing workflow or channels of a standardized file are changed with \"Correct scientific info\" under Details.")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("library.contextLocked")
            }
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
                Text(statusText(status))
                    .font(.callout)
                    .foregroundStyle(status.datasetCount == 0 ? Color.orange : Color.secondary)
                Spacer()
                if appState.library.canMutateLibraryDetailSelection {
                    if status.datasetCount == 0, let choices = mappingChoices[status.sourceID], choices.count > 1 {
                        Menu("Choose mapping…") {
                            ForEach(choices) { choice in
                                Button("\(choice.displayName) (\(choice.id))") { restandardize(group.source, mappingProfileID: choice.id) }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(busySourceIDs.contains(status.sourceID))
                        .accessibilityIdentifier("library.chooseMapping")
                    }
                    if status.datasetCount == 0 {
                        Button(busySourceIDs.contains(status.sourceID) ? "Working…" : "Standardize again") {
                            restandardize(group.source)
                        }
                        .buttonStyle(.borderless)
                        .disabled(busySourceIDs.contains(status.sourceID))
                        .accessibilityIdentifier("library.restandardize")
                    }
                    if needsContext(status, source: group.source) {
                        Button("Fill in missing info…") { amendingSource = group.source }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("library.amendContext")
                    }
                }
            }
        }
    }

    private func statusText(_ status: SourceStatusSummary) -> String {
        if let issue = status.copyIssue {
            return "Original file unavailable (\(issue)) · standardization cannot be repeated"
        }
        switch status.standardization {
        case .pending:
            return "Original file stored · not standardized yet"
        case let .notStandardized(code, detail):
            let next = StandardizationRefusalText.nextStep(code).map { "\nNext: \($0)" } ?? ""
            return "Original file stored · not standardized, no dataset was made (\(StandardizationRefusalText.reason(code))): \(detail)\(next)"
        case .standardized:
            if status.datasetCount == 0 { return "Original file stored · standardized dataset missing" }
            return "Original file stored · standardized" + (status.notice.map { "\nCheck: \($0)" } ?? "")
        }
    }

    private func needsScienceContext(_ status: SourceStatusSummary, source: AssetRecord) -> Bool {
        let unknownWorkflow = !(status.workflowOrigin.isScientificFact && status.workflowID != nil)
        let isDAT = ((source.originalFilename ?? "") as NSString).pathExtension.lowercased() == "dat"
        return unknownWorkflow || (isDAT && status.effectiveChannels == nil)
    }

    /// Whether something can still be filled in: with a dataset only the measurement time can.
    private func needsContext(_ status: SourceStatusSummary, source: AssetRecord) -> Bool {
        status.measuredAtOrigin == .fallback
            || (status.datasetCount == 0 && (status.effectiveChannels?.count ?? 0) > 1
                && status.effectiveChannels?.contains { $0.device == nil } == true)
            || (needsScienceContext(status, source: source) && (status.datasetCount == 0 || status.measuredAtOrigin == .unknown))
    }

    private func restandardize(_ source: AssetRecord, mappingProfileID: String? = nil) {
        busySourceIDs.insert(source.id)
        actionError = nil
        let result = appState.restandardizeV2Source(sourceID: source.id, sample: sample, mappingProfileID: mappingProfileID)
        busySourceIDs.remove(source.id)
        if case let .failure(error) = result { actionError = error.localizedDescription }
        reloadToken += 1
    }

    @ViewBuilder
    private func datasetDetailBlock(
        _ dataset: AssetRecord, source: AssetRecord, canDeleteIndividually: Bool, sourceTitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Divider()
            HStack(alignment: .center, spacing: AppSpacing.sm) {
                Text(dataset.id)
                    .font(.callout.monospaced())
                Text("rev \(dataset.currentRevision)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if canDeleteIndividually && appState.library.canMutateLibraryDetailSelection {
                    Button("Delete Dataset") {
                        beginDeleteDataset(dataset, sourceTitle: sourceTitle)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                }
            }

            if dataset.format == AFMDatasetCodec.format {
                autoPlotRow(for: dataset.id)
                afmDatasetDetails(for: dataset.id)
            } else {
                Text("Format: \(dataset.format)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if dataset.format == MeasurementTableCodec.format { correctionRow(for: source, datasetID: dataset.id) }
            }
        }
    }

    private func correctionRow(for source: AssetRecord, datasetID: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
            if let state = correctionStates[datasetID] {
                Text(mappingText(state.current))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("library.datasetMapping")
            }
            Spacer()
            if appState.library.canMutateLibraryDetailSelection {
                Button("Correct scientific info…") { correctingDataset = DatasetCorrectionTarget(source: source, datasetID: datasetID) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("library.correctDataset")
            }
        }
    }

    private func mappingText(_ facts: CorrectionFacts) -> String {
        let mapping = facts.profileID.map { "Mapping: \($0)" } ?? "Mapping: not mapped"
        let channels = facts.effectiveChannels.map { " · channels \($0.map(\.id).joined(separator: ", "))" } ?? ""
        let device = facts.conditions[ConditionFieldCatalog.deviceID].map { " · device \($0.value)" } ?? ""
        return mapping + " · workflow \(facts.workflowID ?? "not confirmed")" + channels + device
    }

    @ViewBuilder
    private func autoPlotRow(for datasetID: String) -> some View {
        let report = appState.latestAutoPlotReport(datasetID: datasetID)
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
            if let report {
                Text(report.result.displayText)
                    .font(.callout)
                    .foregroundStyle(report.result.isSuccess ? Color.secondary : Color.orange)
            }
            Spacer()
            if appState.library.canMutateLibraryDetailSelection {
                Button(retryTitle(report)) { appState.runAutoPlot(datasetID: datasetID) }
                    .buttonStyle(.borderless)
                    .disabled(appState.autoPlotUnavailableReason != nil)
                    .accessibilityIdentifier("library.runAutoPlot")
            }
        }
    }

    private func retryTitle(_ report: AutoPlotReport?) -> String {
        if case .failed? = report?.result { return "Retry auto plot" }
        return "Run auto plot"
    }

    @ViewBuilder
    private func afmDatasetDetails(for datasetID: String) -> some View {
        switch loadedAFMByDatasetID[datasetID] {
        case .none:
            EmptyView()
        case let .some(.failure(error)):
            Text("Dataset read error: \(error.localizedDescription)")
                .font(.callout)
                .foregroundStyle(.red)
        case let .some(.success(loaded)):
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                if loaded.sourceAvailability != .available {
                    Text("Source status: \(sourceAvailabilityLabel(loaded.sourceAvailability))")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                let cols = loaded.dataset.xCoordinates.count
                let rows = loaded.dataset.yCoordinates.count
                ForEach(loaded.dataset.channels, id: \.id) { channel in
                    let unit = channel.canonicalUnit.isEmpty ? "unknown" : channel.canonicalUnit
                    let sourceUnit = channel.sourceUnit.isEmpty ? "unknown" : channel.sourceUnit
                    Text("• \(channel.displayLabel) [\(unit), source: \(sourceUnit)] (\(rows)×\(cols))")
                        .font(.callout)
                }
            }
        }
    }

    @ViewBuilder
    private func detailRow(_ label: String, _ value: String, monospaced: Bool) -> some View {
        GridRow {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(value)
                .font(monospaced ? .callout.monospaced() : .callout)
        }
    }

    private func displayTitle(for source: AssetRecord) -> String {
        if let filename = source.originalFilename?.trimmingCharacters(in: .whitespacesAndNewlines),
           !filename.isEmpty {
            return filename
        }
        return "Measurement"
    }

    /// Shown from the confirmed workflow, else from the file suffix; never from `assets.format`
    /// (new Sources all carry the generic `source_file_v1`). Unknown stays "Unclassified".
    private func friendlyWorkflowLabel(for source: AssetRecord) -> String {
        let format = source.format
        if format == AFMIBWStandardizationAdapter.formatID || format.hasPrefix("afm-") { return "AFM" }
        if let status = sourceStatuses[source.id], status.workflowOrigin.isConfirmed, let workflow = status.workflowID {
            return workflow
        }
        switch ((source.originalFilename ?? "") as NSString).pathExtension.lowercased() {
        case "ibw": return "AFM"
        case "dat": return "PPMS data"
        case "lvm": return "Zurich LVM"
        case "txt": return "Text data"
        default: return format == LibraryAssetService.genericSourceFormat ? "Unclassified" : format
        }
    }

    private func primarySummary(for group: SampleSourceGroup) -> String? {
        if group.datasets.isEmpty {
            return "No standardized dataset"
        }
        if group.datasets.count == 1, let dataset = group.datasets.first,
           case let .some(.success(loaded)) = loadedAFMByDatasetID[dataset.id] {
            let cols = loaded.dataset.xCoordinates.count
            let rows = loaded.dataset.yCoordinates.count
            let channelNames = loaded.dataset.channels.map(\.displayLabel).joined(separator: ", ")
            if channelNames.isEmpty {
                return "\(rows)×\(cols)"
            }
            return "\(loaded.dataset.channels.count) channel(s) (\(channelNames)) · \(rows)×\(cols)"
        }
        return "\(group.datasets.count) dataset(s)"
    }

    private func sourceOrDatasetIssue(for group: SampleSourceGroup) -> String? {
        for dataset in group.datasets {
            switch loadedAFMByDatasetID[dataset.id] {
            case let .some(.failure(error)):
                return "Read error: \(error.localizedDescription)"
            case let .some(.success(loaded)) where loaded.sourceAvailability != .available:
                return "Source \(sourceAvailabilityLabel(loaded.sourceAvailability))"
            default:
                continue
            }
        }
        return nil
    }

    private func sourceAvailabilityLabel(_ availability: SourceAvailability) -> String {
        switch availability {
        case .available:
            return "available"
        case .missing:
            return "missing"
        case let .corrupt(reason):
            return "corrupt (\(reason))"
        }
    }

    private func beginDeleteSource(_ group: SampleSourceGroup) {
        actionError = nil
        let target = LibraryAssetService.AssetDeletionTarget.source(group.source.id)
        switch appState.planV2AssetDeletion(target: target) {
        case let .success(plan):
            confirmationContext = DeletionConfirmationContext(
                kind: .measurement(
                    title: displayTitle(for: group.source),
                    datasetCount: group.datasets.count,
                    isSingleDataset: false,
                    plan: plan
                ),
                onConfirm: {
                    switch appState.commitV2AssetDeletion(
                        target: target,
                        plan: plan,
                        operationPrefix: "delete-source-\(group.source.id)"
                    ) {
                    case .success:
                        reloadToken += 1
                    case let .failure(error):
                        actionError = error.localizedDescription
                    }
                },
                onCancel: {}
            )
        case let .failure(error):
            actionError = error.localizedDescription
        }
    }

    private func beginDeleteDataset(_ dataset: AssetRecord, sourceTitle: String) {
        actionError = nil
        let target = LibraryAssetService.AssetDeletionTarget.dataset(dataset.id)
        switch appState.planV2AssetDeletion(target: target) {
        case let .success(plan):
            confirmationContext = DeletionConfirmationContext(
                kind: .measurement(
                    title: sourceTitle,
                    datasetCount: 1,
                    isSingleDataset: true,
                    plan: plan
                ),
                onConfirm: {
                    switch appState.commitV2AssetDeletion(
                        target: target,
                        plan: plan,
                        operationPrefix: "delete-dataset-\(dataset.id)"
                    ) {
                    case .success:
                        reloadToken += 1
                    case let .failure(error):
                        actionError = error.localizedDescription
                    }
                },
                onCancel: {}
            )
        case let .failure(error):
            actionError = error.localizedDescription
        }
    }

    private func reloadAssets() {
        loadError = nil
        actionError = nil
        switch appState.loadV2SourceGroups(for: sample) {
        case let .failure(error):
            sourceGroups = []
            sourceStatuses = [:]
            correctionStates = [:]
            loadedAFMByDatasetID = [:]
            loadError = error.localizedDescription
        case let .success(groups):
            let uid = sample.sampleUID ?? sample.id
            if case let .success(all) = appState.loadFormalPlotSummaries() {
                plots = all.filter { $0.sampleUIDs.contains(uid) }
            } else {
                plots = []
            }
            sourceGroups = groups
            sourceStatuses = appState.loadV2SourceStatuses(for: sample)
            mappingChoices = sourceStatuses.values.reduce(into: [:]) { choices, status in
                guard case .notStandardized("mapping_conflict", _) = status.standardization else { return }
                choices[status.sourceID] = appState.loadV2MappingChoices(sourceID: status.sourceID, fileName: status.originalFileName)
            }
            var datasets: [String: Result<LoadedDataset<CanonicalAFMDataset>, Error>] = [:]
            for group in groups {
                for dataset in group.datasets where dataset.format == AFMDatasetCodec.format {
                    datasets[dataset.id] = appState.loadV2AFMDataset(datasetID: dataset.id)
                }
            }
            loadedAFMByDatasetID = datasets
            var states: [String: DatasetCorrectionState] = [:]
            for group in groups {
                for dataset in group.datasets where dataset.format == MeasurementTableCodec.format {
                    if case let .success(state) = appState.loadV2CorrectionState(sourceID: group.source.id, datasetID: dataset.id) {
                        states[dataset.id] = state
                    }
                }
            }
            correctionStates = states
        }
    }
}

/// Which Dataset of which Source the correction sheet was opened for.
private struct DatasetCorrectionTarget: Identifiable {
    let source: AssetRecord
    let datasetID: String
    var id: String { datasetID }
}
